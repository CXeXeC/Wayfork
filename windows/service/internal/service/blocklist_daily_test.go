package service

import (
	"context"
	"errors"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"wayfork/service/internal/core"
)

// hourly is a clock whose hours pass when the test says so.
type hourly struct {
	fakeClock
	ticks chan time.Time
	// idle holds a token while KeepUpdated waits for the next hour.
	idle chan struct{}
}

func (h *hourly) After(time.Duration) <-chan time.Time {
	h.idle <- struct{}{}
	return h.ticks
}

func newHourly() *hourly {
	clock := &hourly{ticks: make(chan time.Time), idle: make(chan struct{}, 1)}
	clock.now = time.Date(2026, 12, 25, 12, 0, 0, 0, time.UTC)
	return clock
}

// tick lets the time go by and starts the next check.
func (h *hourly) tick(d time.Duration) {
	<-h.idle
	h.Advance(d)
	h.ticks <- time.Time{}
}

// pass returns when that check is over.
func (h *hourly) pass(d time.Duration) {
	h.tick(d)
	<-h.idle
	h.idle <- struct{}{}
}

type server struct {
	version atomic.Value
	offline atomic.Bool
	asked   atomic.Int32
}

func (s *server) fetch(context.Context) ([]byte, error) {
	s.asked.Add(1)
	if s.offline.Load() {
		return nil, errors.New("no such host")
	}
	return downloaded(s.version.Load().(string)), nil
}

func newDailyBlockLists(t *testing.T) (*BlockLists, *hourly, *server) {
	t.Helper()
	lists, _ := newTestBlockLists(t)
	clock := newHourly()
	lists.deps.Clock = clock
	remote := &server{}
	remote.version.Store("202612251240")
	lists.fetch = remote.fetch
	return lists, clock, remote
}

func keepUpdated(t *testing.T, lists *BlockLists) {
	t.Helper()
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() { defer close(done); lists.KeepUpdated(ctx) }()
	t.Cleanup(func() { cancel(); <-done })
}

// No app is connected in this test: the switch was stored earlier.
func TestDailyUpdateRunsWithoutTheApp(t *testing.T) {
	lists, clock, remote := newDailyBlockLists(t)
	if err := lists.storeDaily(true); err != nil {
		t.Fatal(err)
	}
	keepUpdated(t, lists)
	clock.pass(time.Hour)
	if status := lists.Status(); status.Version != "202612251240" || remote.asked.Load() != 1 {
		t.Fatalf("at the start: %+v, asked %d times", status, remote.asked.Load())
	}

	remote.version.Store("202612261240")
	clock.pass(20 * time.Hour)
	if remote.asked.Load() != 1 {
		t.Error("asked again within a day")
	}
	clock.pass(4 * time.Hour)
	if status := lists.Status(); status.Version != "202612261240" || remote.asked.Load() != 2 {
		t.Errorf("a day later: %+v, asked %d times", status, remote.asked.Load())
	}
	// The same list again: checked, not replaced.
	updated := lists.Status().UpdatedAt.Time
	clock.pass(25 * time.Hour)
	if status := lists.Status(); !status.UpdatedAt.Equal(updated) || !status.CheckedAt.After(updated) {
		t.Errorf("nothing new: %+v", status)
	}
}

// The service starts with the PC, remembers the switch and needs no app.
func TestDailyUpdateCatchesUpAfterThePCWasOff(t *testing.T) {
	supervisor, _, _, _, _, env := newTestSupervisor(t)
	install(t, env, "installed", "202609150000")
	if result := supervisor.SetBlockListDaily(context.Background(), core.BlockListDaily{}); result.Error != "" || result.Changed {
		t.Fatalf("switched off: %+v", result)
	}
	if err := supervisor.blockLists.storeDaily(true); err != nil {
		t.Fatal(err)
	}

	hub := NewHub(env.Layout.LogDir, nil)
	defer hub.Close()
	remote := &server{}
	remote.version.Store("202612251240")
	restarted := NewSupervisor(env, hub, Dependencies{
		Processes: &compiler{}, Network: newFakeNetwork(), Resolver: &fakeResolver{},
	})
	clock := newHourly()
	restarted.blockLists.fetch, restarted.blockLists.deps.Clock = remote.fetch, clock
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	restarted.Bootstrap(ctx)
	clock.pass(blockListFirstCheck)
	if status := restarted.GetBlockList(ctx); status.Version != "202612251240" {
		t.Errorf("not updated: %+v", status)
	}
}

func TestDailyUpdateRetriesWithoutInternet(t *testing.T) {
	lists, clock, remote := newDailyBlockLists(t)
	failures := countFailures(lists.hub)
	remote.offline.Store(true)
	result := lists.SetDaily(context.Background(), true)
	if !strings.Contains(result.Error, "no such host") || result.Status.Version != "202609150000" {
		t.Fatalf("offline: %+v", result)
	}
	keepUpdated(t, lists)
	for range 3 {
		clock.pass(time.Hour)
	}
	if status := lists.Status(); status.CheckedAt != nil || contents(t, lists.Path()) != "installed" {
		t.Errorf("still offline: %+v", status)
	}
	if failures.Load() != 1 {
		t.Errorf("the same failure was logged %d times", failures.Load())
	}

	remote.offline.Store(false)
	clock.pass(time.Hour)
	if status := lists.Status(); status.Version != "202612251240" {
		t.Errorf("back online: %+v", status)
	}
}

func countFailures(hub *Hub) *atomic.Int32 {
	count := &atomic.Int32{}
	hub.Mirror = func(line core.LogLine) {
		if strings.Contains(line.Message, "block list update failed") {
			count.Add(1)
		}
	}
	return count
}

func TestDailyUpdateObeysTheSwitch(t *testing.T) {
	lists, clock, remote := newDailyBlockLists(t)
	keepUpdated(t, lists)
	clock.pass(48 * time.Hour)
	if remote.asked.Load() != 0 {
		t.Fatal("asked before the app switched it on")
	}
	if result := lists.SetDaily(context.Background(), true); !result.Changed || remote.asked.Load() != 1 {
		t.Fatalf("switched on: %+v", result)
	}
	if result := lists.SetDaily(context.Background(), false); result.Changed || !result.Status.Available {
		t.Fatalf("switched off: %+v", result)
	}
	clock.pass(48 * time.Hour)
	if remote.asked.Load() != 1 {
		t.Error("asked while switched off")
	}
	// Update now works all the same.
	if result := lists.Update(context.Background()); result.Error != "" || remote.asked.Load() != 2 {
		t.Errorf("by hand: %+v", result)
	}
}

// slow holds every download until the test lets it go.
func slow(lists *BlockLists, remote *server) (started, release chan struct{}) {
	started, release = make(chan struct{}, 8), make(chan struct{})
	lists.fetch = func(ctx context.Context) ([]byte, error) {
		started <- struct{}{}
		select {
		case <-release:
			return remote.fetch(ctx)
		case <-ctx.Done():
			return nil, ctx.Err()
		}
	}
	return started, release
}

func TestUpdateNowDuringTheDailyUpdate(t *testing.T) {
	lists, _, remote := newDailyBlockLists(t)
	started, release := slow(lists, remote)
	var wait sync.WaitGroup
	results := make([]core.BlockListUpdateResult, 3)
	wait.Add(3)
	go func() { defer wait.Done(); results[0] = lists.SetDaily(context.Background(), true) }()
	<-started
	go func() { defer wait.Done(); results[1] = lists.Update(context.Background()) }()
	// Switched off meanwhile: that must hold although it has to wait too.
	go func() { defer wait.Done(); results[2] = lists.SetDaily(context.Background(), false) }()
	for lists.daily() {
		time.Sleep(time.Millisecond)
	}
	if len(started) != 0 {
		t.Error("two downloads at once")
	}
	close(release)
	wait.Wait()
	for i, result := range results {
		if result.Error != "" || result.Changed != (i == 0) || result.Status.Version != "202612251240" {
			t.Errorf("%d: %+v", i, result)
		}
	}
	if remote.asked.Load() != 2 || lists.daily() {
		t.Errorf("asked %d times, daily %v", remote.asked.Load(), lists.daily())
	}
}

// A list the user picks while the daily update runs is not replaced by the one before.
func TestOwnListPickedDuringTheDailyUpdate(t *testing.T) {
	lists, clock, remote := newDailyBlockLists(t)
	started, release := slow(lists, remote)
	keepUpdated(t, lists)
	var wait sync.WaitGroup
	wait.Add(2)
	go func() { defer wait.Done(); lists.SetDaily(context.Background(), true) }()
	<-started
	go func() {
		defer wait.Done()
		lists.SetCustom(context.Background(), core.CustomBlockList{Source: `C:\Lists\hosts`, Text: "ads.example"})
	}()
	close(release)
	wait.Wait()
	clock.pass(48 * time.Hour)
	if status := lists.Status(); status.Source != `C:\Lists\hosts` || remote.asked.Load() != 1 {
		t.Errorf("%+v, asked %d times", status, remote.asked.Load())
	}
}

// Quitting the app does not end a download it started, stopping the service does, and
// quietly.
func TestDailyUpdateWhenTheAppOrTheServiceEnds(t *testing.T) {
	supervisor, hub, _, _, _, env := newTestSupervisor(t)
	install(t, env, "installed", "202609150000")
	failures := countFailures(hub)
	lists := supervisor.blockLists
	clock := newHourly()
	lists.deps.Processes, lists.deps.Clock = &compiler{}, clock
	remote := &server{}
	remote.version.Store("202612251240")
	started, release := slow(lists, remote)

	service, stop := context.WithCancel(context.Background())
	if err := lists.storeDaily(true); err != nil {
		t.Fatal(err)
	}
	stopped := make(chan struct{})
	go func() { defer close(stopped); lists.KeepUpdated(service) }()
	clock.tick(time.Hour)
	<-started
	stop()
	<-stopped
	if status := lists.Status(); status.Version != "202609150000" || failures.Load() != 0 {
		t.Errorf("service stop: %+v", status)
	}

	app, quit := context.WithCancel(context.Background())
	result := make(chan core.BlockListUpdateResult)
	go func() { result <- supervisor.SetBlockListDaily(app, core.BlockListDaily{Enabled: true}) }()
	<-started
	quit()
	close(release)
	if got := <-result; !got.Changed || got.Status.Version != "202612251240" {
		t.Errorf("app quit: %+v", got)
	}
}

// Turn Off cleans up run\ and leaves the update, its working files and the switch alone.
func TestTurnOffDuringTheDailyUpdate(t *testing.T) {
	supervisor, _, _, _, _, env := newTestSupervisor(t)
	install(t, env, "installed", "202609150000")
	lists := supervisor.blockLists
	lists.deps.Processes = &compiler{after: func() { supervisor.Stop(context.Background()) }}
	lists.fetch = func(context.Context) ([]byte, error) { return downloaded("202612251240"), nil }

	result := supervisor.SetBlockListDaily(context.Background(), core.BlockListDaily{Enabled: true})
	if result.Error != "" || !result.Changed || !lists.daily() {
		t.Errorf("%+v, daily %v", result, lists.daily())
	}
}

func TestDailyUpdateOfAnOwnList(t *testing.T) {
	lists, clock, remote := newDailyBlockLists(t)
	const address = "https://lists.example/l.txt"
	var asked []string
	body, fails := []byte("ads.example\n"), error(nil)
	lists.fetchOwn = func(_ context.Context, address string) ([]byte, error) {
		asked = append(asked, address)
		return body, fails
	}
	// The app loads it the first time.
	if result := lists.SetCustom(context.Background(), core.CustomBlockList{Source: address, Text: string(body)}); result.Error != "" {
		t.Fatal(result.Error)
	}
	if err := lists.storeDaily(true); err != nil {
		t.Fatal(err)
	}
	keepUpdated(t, lists)
	clock.pass(time.Hour)
	if len(asked) != 0 {
		t.Fatal("asked although just loaded")
	}

	clock.pass(24 * time.Hour)
	if status := lists.Status(); len(asked) != 1 || asked[0] != address || !status.CheckedAt.After(status.UpdatedAt.Time) {
		t.Errorf("unchanged list: %+v, asked %v", status, asked)
	}
	body = []byte("ads.example\nmore.example\n")
	clock.pass(24 * time.Hour)
	if status := lists.Status(); status.Entries != 2 || status.Source != address {
		t.Errorf("changed list: %+v", status)
	}
	for name, bad := range map[string]struct {
		body []byte
		err  error
	}{
		"offline":  {nil, errors.New("no such host")},
		"web page": {[]byte("<!DOCTYPE html>"), nil},
		"archive":  {[]byte("PK\x03\x04\x00"), nil},
		"oversize": {make([]byte, core.MaxBlockListBytes+1), nil},
	} {
		body, fails = bad.body, bad.err
		clock.pass(24 * time.Hour)
		if status := lists.Status(); status.Entries != 2 || status.Source != address {
			t.Errorf("%s: %+v", name, status)
		}
	}
	if remote.asked.Load() != 0 {
		t.Error("the standard list was downloaded")
	}
}
