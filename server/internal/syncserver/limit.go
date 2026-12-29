package syncserver

import (
	"cmp"
	"maps"
	"slices"
	"sync"
	"time"
)

// limiter allows a number of attempts per key within a sliding window. Ten tries a minute per
// address and per account for signing up or in: auth keys are long, but the password behind one
// may not be.
type limiter struct {
	mu     sync.Mutex
	max    int
	window time.Duration
	now    func() time.Time
	hits   map[string][]time.Time
	swept  time.Time // the last time keys nobody used were forgotten
}

// maxKeys is as many keys as are kept: past it, a key not seen yet waits for the next sweep, so a
// flood of addresses neither fills the memory nor gets past the limit. Failures are counted all the
// same: see failed.
const maxKeys = 100000

func newLimiter(max int, window time.Duration, now func() time.Time) *limiter {
	return &limiter{max: max, window: window, now: now, hits: map[string][]time.Time{}}
}

// tooMany counts an attempt under every key and reports whether any of them is over the limit.
func (l *limiter) tooMany(keys ...string) bool {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.count(keys...)
}

func (l *limiter) count(keys ...string) bool {
	now := l.now()
	limited := false
	for _, key := range keys {
		if limited {
			break // the first key over its limit is enough: the next ones are not counted (nor kept)
		}
		if _, known := l.hits[key]; !known && len(l.hits) >= maxKeys {
			limited = true
			break
		}
		recent := l.recent(key, now)
		recent = append(recent, now)
		if len(recent) > l.max+1 {
			recent = recent[len(recent)-l.max-1:]
		}
		l.hits[key] = recent
		limited = limited || len(recent) > l.max
	}
	// Forget keys nobody used for a while, so the map does not grow forever; once a window at most,
	// not at every attempt
	if len(l.hits) > 10000 && now.Sub(l.swept) > l.window {
		l.forgetOld(now)
	}
	return limited
}

// allow counts an attempt under the key and reports whether it is within the limit. One refused is
// not counted, unlike in tooMany: for quotas, which would otherwise stay used up for as long as
// anyone kept asking.
func (l *limiter) allow(key string) bool {
	l.mu.Lock()
	defer l.mu.Unlock()
	return !l.usedUp(key) && !l.count(key)
}

// failed counts a failure under the key, for over to tell later. With no room left it makes some,
// as a failure not counted would be a guess for free: whoever filled it with other keys would be
// past the limit.
func (l *limiter) failed(key string) {
	l.mu.Lock()
	defer l.mu.Unlock()
	if _, known := l.hits[key]; !known && len(l.hits) >= maxKeys {
		l.makeRoom(l.now())
	}
	l.count(key)
}

// makeRoom forgets the keys nobody used for a while and, if that is not enough, those with the
// fewest hits, the oldest first: the ones close to their limit stay. A tenth at once, not to go
// through all of them at every failure.
func (l *limiter) makeRoom(now time.Time) {
	l.forgetOld(now)
	excess := len(l.hits) - maxKeys*9/10
	if excess <= 0 {
		return
	}
	keys := slices.Collect(maps.Keys(l.hits))
	slices.SortFunc(keys, func(x, y string) int {
		a, b := l.hits[x], l.hits[y]
		return cmp.Or(cmp.Compare(len(a), len(b)), a[len(a)-1].Compare(b[len(b)-1]))
	})
	for _, key := range keys[:excess] {
		delete(l.hits, key)
	}
}

func (l *limiter) forgetOld(now time.Time) {
	l.swept = now
	for key, hits := range l.hits {
		if len(hits) == 0 || now.Sub(hits[len(hits)-1]) > l.window { // hits are in order
			delete(l.hits, key)
		}
	}
}

// over reports whether the key used up its attempts, without counting one: for limits on
// failures, counted with failed or tooMany once they happen.
func (l *limiter) over(key string) bool {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.usedUp(key)
}

func (l *limiter) usedUp(key string) bool {
	if _, found := l.hits[key]; !found {
		return false
	}
	recent := l.recent(key, l.now())
	l.hits[key] = recent
	return len(recent) >= l.max
}

// recent filters the key's hits in place: store the result back.
func (l *limiter) recent(key string, now time.Time) []time.Time {
	kept := l.hits[key][:0]
	for _, t := range l.hits[key] {
		if now.Sub(t) <= l.window {
			kept = append(kept, t)
		}
	}
	return kept
}
