// Run inside the pinned Moonbase Go module. Only the Plex endpoints are
// simulated; Watch Party authentication, membership and transport use plex.New.
package main

import (
	"encoding/json"
	"log"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"sync"

	"github.com/Moonfin-Client/Plugin/Go/internal/plex"
)

type plexFixture struct {
	clip     string
	mu       sync.Mutex
	timeline map[string][]string
}

func (f *plexFixture) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	token := r.Header.Get("X-Plex-Token")
	if token == "" {
		token = r.URL.Query().Get("X-Plex-Token")
	}
	if r.URL.Path == "/fixture-timeline" {
		f.mu.Lock()
		defer f.mu.Unlock()
		writeJSON(w, f.timeline)
		return
	}
	if token != "pms-host" && token != "pms-guest" {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}

	switch r.URL.Path {
	case "/myplex/account":
		if token == "pms-guest" {
			w.WriteHeader(http.StatusForbidden)
			return
		}
		writeJSON(w, map[string]any{})
	case "/api/v2/user":
		if token == "pms-host" {
			writeJSON(w, map[string]any{"id": 1, "username": "Host"})
		} else {
			writeJSON(w, map[string]any{"id": 2, "username": "Guest"})
		}
	case "/library/metadata/100":
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{
			"MediaContainer": {"Metadata": [{
				"ratingKey": "100",
				"type": "movie",
				"title": "Plex Watch Party Fixture",
				"duration": 18000,
				"Media": [{"id": 1, "duration": 18000, "container": "mp4",
					"Part": [{"id": 1, "key": "/library/parts/1/file.mp4", "duration": 18000}]}]
			}]}
		}`))
	case "/library/parts/1/file.mp4":
		w.Header().Set("Content-Type", "video/mp4")
		http.ServeFile(w, r, f.clip)
	case "/:/timeline":
		session := r.URL.Query().Get("X-Plex-Session-Identifier")
		f.mu.Lock()
		f.timeline[token] = append(f.timeline[token], session)
		f.mu.Unlock()
		w.WriteHeader(http.StatusOK)
	default:
		http.NotFound(w, r)
	}
}

func writeJSON(w http.ResponseWriter, payload any) {
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(payload)
}

func main() {
	if len(os.Args) != 2 {
		log.Fatal("Usage: plex-watch-party-fixture /absolute/path/to/Demo.mp4")
	}
	if err := run(os.Args[1]); err != nil {
		log.Fatal(err)
	}
}

func run(clip string) error {
	fixture := &plexFixture{clip: clip, timeline: make(map[string][]string)}
	pms := httptest.NewServer(fixture)
	defer pms.Close()
	data, err := os.MkdirTemp("", "moonbase-plex-test-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(data)

	companion, err := plex.New(plex.Config{PMS: pms.URL, PlexTV: pms.URL, DataDir: data, Version: "1.0.0"})
	if err != nil {
		return err
	}
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return err
	}

	log.Printf("TEST_RUNNER_MOONFIN_PLEX_PARTY_PMS=%s", pms.URL)
	log.Printf("TEST_RUNNER_MOONFIN_PLEX_PARTY_COMPANION=http://%s", listener.Addr())
	return http.Serve(listener, companion)
}
