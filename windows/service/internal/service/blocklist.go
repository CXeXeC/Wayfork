package service

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"sync"
	"time"

	"wayfork/service/internal/core"
)

const (
	blockListDownloadTimeout = 60 * time.Second
	blockListCompileTimeout  = 60 * time.Second
)

// BlockLists keeps the block list sing-box reads: a copy in the service's own data
// directory, seeded from the one the MSI installs and replaced by updates. sing-box
// watches the file, so a replacement takes effect without a restart.
type BlockLists struct {
	env  Environment
	hub  *Hub
	deps Dependencies
	// fetch downloads the current list; replaced in tests.
	fetch func(ctx context.Context) ([]byte, error)

	mu sync.Mutex
}

// NewBlockLists makes the keeper; it touches no file until asked.
func NewBlockLists(env Environment, hub *Hub, deps Dependencies) *BlockLists {
	return &BlockLists{env: env, hub: hub, deps: deps, fetch: fetchBlockList}
}

func fetchBlockList(ctx context.Context) ([]byte, error) {
	ctx, cancel := context.WithTimeout(ctx, blockListDownloadTimeout)
	defer cancel()
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, core.BlockListURL, nil)
	if err != nil {
		return nil, err
	}
	request.Header.Set("User-Agent", "Wayfork")
	response, err := http.DefaultClient.Do(request)
	if err != nil {
		return nil, err
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("the server answered %s", response.Status)
	}
	// One byte past the limit, so an oversized file is refused and not cut short.
	return io.ReadAll(io.LimitReader(response.Body, core.MaxBlockListBytes+1))
}

// Path is the compiled list sing-box is pointed at.
func (b *BlockLists) Path() string { return filepath.Join(b.env.BlockListDir(), "block-ads.srs") }

// Prepare makes sure Path holds the newest list at hand and returns it. An installed
// list newer than the downloaded one (after an upgrade) replaces it.
func (b *BlockLists) Prepare() (string, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.Path(), b.prepareLocked()
}

func (b *BlockLists) prepareLocked() error {
	_, statErr := os.Stat(b.Path())
	present := statErr == nil
	bundled, err := os.ReadFile(b.env.BlockListPath())
	if err != nil {
		if present {
			return nil
		}
		return fmt.Errorf("no installed block list: %w", err)
	}
	installed := readSidecar(sidecarPath(b.env.BlockListPath()))
	if present && !core.NewerBlockList(installed.Version, readSidecar(sidecarPath(b.Path())).Version) {
		return nil
	}
	if err := os.MkdirAll(b.env.BlockListDir(), 0o700); err != nil {
		return err
	}
	if err := core.WriteFileAtomic(b.Path(), bundled, 0o600); err != nil {
		return err
	}
	return b.writeSidecar(installed)
}

// Status describes the list in use.
func (b *BlockLists) Status() core.BlockListStatus {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.statusLocked()
}

func (b *BlockLists) statusLocked() core.BlockListStatus {
	if err := b.prepareLocked(); err != nil {
		return core.BlockListStatus{}
	}
	return core.BlockListStatus{Available: true, BlockListSidecar: readSidecar(sidecarPath(b.Path()))}
}

// Update downloads the list, checks and compiles it, and only then replaces the one in
// use. Any failure leaves the current list as it was.
func (b *BlockLists) Update(ctx context.Context) core.BlockListUpdateResult {
	b.mu.Lock()
	defer b.mu.Unlock()
	changed, err := b.updateLocked(ctx)
	result := core.BlockListUpdateResult{Changed: changed, Status: b.statusLocked()}
	if err != nil {
		result.Error = err.Error()
		b.hub.Log(core.LogLevelWarning, "block list update failed: "+err.Error())
		return result
	}
	if changed {
		b.hub.Log(core.LogLevelInfo, fmt.Sprintf("block list updated: version %s, %d entries",
			result.Status.Version, result.Status.Entries))
	}
	return result
}

func (b *BlockLists) updateLocked(ctx context.Context) (bool, error) {
	if err := b.prepareLocked(); err != nil {
		return false, err
	}
	data, err := b.fetch(ctx)
	if err != nil {
		return false, fmt.Errorf("download failed: %w", err)
	}
	list, err := core.ParseBlockList(data)
	if err != nil {
		return false, fmt.Errorf("the downloaded list was refused: %w", err)
	}
	current := readSidecar(sidecarPath(b.Path()))
	now := core.NewTimestamp(b.deps.Clock.Now())
	if !core.NewerBlockList(list.Version, current.Version) {
		current.CheckedAt = &now
		return false, b.writeSidecar(current)
	}
	if err := b.compile(ctx, list.Entries); err != nil {
		return false, err
	}
	return true, b.writeSidecar(core.BlockListSidecar{
		Name: current.Name, Homepage: current.Homepage, License: current.License,
		Version: list.Version, Entries: len(list.Entries), UpdatedAt: &now, CheckedAt: &now,
	})
}

// compile turns the entries into a .srs with the bundled sing-box and renames it over
// the list in use.
func (b *BlockLists) compile(ctx context.Context, entries []string) error {
	if !b.env.DevMode && b.deps.Binaries != nil {
		if _, err := b.deps.Binaries.Validate(b.env.SingBoxPath()); err != nil {
			return errors.New("refusing to run an untrusted sing-box")
		}
	}
	source, err := core.BlockListSource(entries)
	if err != nil {
		return err
	}
	sourcePath := filepath.Join(b.env.BlockListDir(), "block-ads.source.json")
	compiled := b.Path() + ".new"
	defer os.Remove(sourcePath)
	defer os.Remove(compiled)
	if err := core.WriteFileAtomic(sourcePath, source, 0o600); err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(ctx, blockListCompileTimeout)
	defer cancel()
	result, err := b.deps.Processes.Run(ctx, ProcessSpec{
		Executable: b.env.SingBoxPath(),
		Args:       []string{"rule-set", "compile", "--output", compiled, sourcePath},
		WorkingDir: b.env.BlockListDir(),
	})
	if err != nil {
		return fmt.Errorf("cannot run sing-box: %w", err)
	}
	if !result.Succeeded() {
		return fmt.Errorf("sing-box could not compile the list: %s", result.Output())
	}
	info, err := os.Stat(compiled)
	if err != nil || info.Size() == 0 {
		return errors.New("sing-box wrote no list")
	}
	return os.Rename(compiled, b.Path())
}

func (b *BlockLists) writeSidecar(sidecar core.BlockListSidecar) error {
	data, err := core.MarshalWire(sidecar)
	if err != nil {
		return err
	}
	return core.WriteFileAtomic(sidecarPath(b.Path()), data, 0o600)
}

func sidecarPath(listPath string) string {
	return listPath[:len(listPath)-len(filepath.Ext(listPath))] + ".json"
}

// readSidecar returns what the sidecar says; a missing or odd one is empty, which
// counts as the oldest version.
func readSidecar(path string) core.BlockListSidecar {
	var sidecar core.BlockListSidecar
	data, err := os.ReadFile(path)
	if err != nil || json.Unmarshal(data, &sidecar) != nil {
		return core.BlockListSidecar{}
	}
	return sidecar
}
