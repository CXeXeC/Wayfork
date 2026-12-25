package service

import (
	"context"
	"crypto/sha256"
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

	// updateMu serializes updates and is held through the download; mu guards the files
	// and is only held for moments, so an apply never waits for a slow server.
	updateMu sync.Mutex
	mu       sync.Mutex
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
	// Plans name the installed file and are refused without it, so a copy alone does not
	// count as an available list.
	bundled, err := os.ReadFile(b.env.BlockListPath())
	if err != nil {
		return fmt.Errorf("no installed block list: %w", err)
	}
	installed := readSidecar(sidecarPath(b.env.BlockListPath()))
	current := readSidecar(sidecarPath(b.Path()))
	if present && (current.Source != "" || !core.NewerBlockList(installed.Version, current.Version)) {
		return nil
	}
	return b.seedLocked(bundled, installed)
}

// seedLocked puts the installed list in use.
func (b *BlockLists) seedLocked(bundled []byte, installed core.BlockListSidecar) error {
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
	if err := b.prepareLocked(); err != nil {
		return core.BlockListStatus{}
	}
	return core.BlockListStatus{Available: true, BlockListSidecar: readSidecar(sidecarPath(b.Path()))}
}

// Update downloads the standard list, checks and compiles it, and only then replaces the
// one in use. Any failure leaves the current list as it was. A user's own list gives way
// to the installed one first, so switching back works offline too.
func (b *BlockLists) Update(ctx context.Context) core.BlockListUpdateResult {
	b.updateMu.Lock()
	defer b.updateMu.Unlock()
	return b.result(b.update(ctx))
}

// SetCustom puts a list of the user's choice in use, with the same care as Update.
func (b *BlockLists) SetCustom(ctx context.Context, custom core.CustomBlockList) core.BlockListUpdateResult {
	b.updateMu.Lock()
	defer b.updateMu.Unlock()
	return b.result(b.setCustom(ctx, custom))
}

func (b *BlockLists) result(changed bool, err error) core.BlockListUpdateResult {
	result := core.BlockListUpdateResult{Changed: changed && err == nil, Status: b.Status()}
	if err != nil {
		result.Error = err.Error()
		b.hub.Log(core.LogLevelWarning, "block list update failed: "+err.Error())
		return result
	}
	if changed {
		b.hub.Log(core.LogLevelInfo, fmt.Sprintf("block list updated: %d entries, %d lines skipped",
			result.Status.Entries, result.Status.Skipped))
	}
	return result
}

func (b *BlockLists) setCustom(ctx context.Context, custom core.CustomBlockList) (bool, error) {
	if custom.Source == "" {
		return false, errors.New("the list has no source")
	}
	if _, err := b.Prepare(); err != nil {
		return false, err
	}
	list, err := core.ParseCustomBlockList(custom.Text)
	if err != nil {
		return false, err
	}
	digest := fmt.Sprintf("%x", sha256.Sum256([]byte(custom.Text)))
	now := core.NewTimestamp(b.deps.Clock.Now())
	if current := b.Status(); current.Source == custom.Source && current.Digest == digest {
		return false, b.install("", func(sidecar *core.BlockListSidecar) { sidecar.CheckedAt = &now })
	}
	compiled, err := b.compile(ctx, list)
	if err != nil {
		return false, err
	}
	defer os.Remove(compiled)
	return true, b.install(compiled, func(sidecar *core.BlockListSidecar) {
		*sidecar = core.BlockListSidecar{
			Source: custom.Source, Digest: digest, Entries: list.Count(), Skipped: list.Skipped,
			UpdatedAt: &now, CheckedAt: &now,
		}
	})
}

// leaveCustom puts the installed list back in use when a user's own one is.
func (b *BlockLists) leaveCustom() error {
	b.mu.Lock()
	defer b.mu.Unlock()
	if readSidecar(sidecarPath(b.Path())).Source == "" {
		return nil
	}
	bundled, err := os.ReadFile(b.env.BlockListPath())
	if err != nil {
		return fmt.Errorf("no installed block list: %w", err)
	}
	return b.seedLocked(bundled, readSidecar(sidecarPath(b.env.BlockListPath())))
}

func (b *BlockLists) update(ctx context.Context) (bool, error) {
	if _, err := b.Prepare(); err != nil {
		return false, err
	}
	if err := b.leaveCustom(); err != nil {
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
	now := core.NewTimestamp(b.deps.Clock.Now())
	if !core.NewerBlockList(list.Version, b.Status().Version) {
		return false, b.install("", func(sidecar *core.BlockListSidecar) { sidecar.CheckedAt = &now })
	}
	compiled, err := b.compile(ctx, list)
	if err != nil {
		return false, err
	}
	defer os.Remove(compiled)
	return true, b.install(compiled, func(sidecar *core.BlockListSidecar) {
		*sidecar = core.BlockListSidecar{
			Name: sidecar.Name, Homepage: sidecar.Homepage, License: sidecar.License,
			Version: list.Version, Entries: len(list.Entries), UpdatedAt: &now, CheckedAt: &now,
		}
	})
}

// install renames the compiled file over the list in use ("" keeps the list) and edits
// its sidecar.
func (b *BlockLists) install(compiled string, edit func(*core.BlockListSidecar)) error {
	b.mu.Lock()
	defer b.mu.Unlock()
	sidecar := readSidecar(sidecarPath(b.Path()))
	if compiled != "" {
		if err := os.Rename(compiled, b.Path()); err != nil {
			return fmt.Errorf("cannot replace the list: %w", err)
		}
	}
	edit(&sidecar)
	return b.writeSidecar(sidecar)
}

// compile turns the list into a .srs with the bundled sing-box, beside the list in
// use, and returns its path.
func (b *BlockLists) compile(ctx context.Context, list core.ParsedBlockList) (string, error) {
	if !b.env.DevMode && b.deps.Binaries != nil {
		if _, err := b.deps.Binaries.Validate(b.env.SingBoxPath()); err != nil {
			return "", errors.New("refusing to run an untrusted sing-box")
		}
	}
	source, err := core.BlockListSource(list)
	if err != nil {
		return "", err
	}
	sourcePath := filepath.Join(b.env.BlockListDir(), "block-ads.source.json")
	compiled := b.Path() + ".new"
	defer os.Remove(sourcePath)
	if err := core.WriteFileAtomic(sourcePath, source, 0o600); err != nil {
		return "", err
	}
	ctx, cancel := context.WithTimeout(ctx, blockListCompileTimeout)
	defer cancel()
	result, err := b.deps.Processes.Run(ctx, ProcessSpec{
		Executable: b.env.SingBoxPath(),
		Args:       []string{"rule-set", "compile", "--output", compiled, sourcePath},
		WorkingDir: b.env.BlockListDir(),
	})
	if err != nil {
		return "", fmt.Errorf("cannot run sing-box: %w", err)
	}
	if !result.Succeeded() {
		return "", fmt.Errorf("sing-box could not compile the list: %s", result.Output())
	}
	info, err := os.Stat(compiled)
	if err != nil || info.Size() == 0 {
		return "", errors.New("sing-box wrote no list")
	}
	return compiled, nil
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
