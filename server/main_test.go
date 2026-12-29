package main

import (
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
)

func TestLogsLeaveRoomsAndInstallCodesOut(t *testing.T) {
	for path, want := range map[string]string{
		"/v1/items":                "/v1/items",
		"/v1/relay/abc":            "/v1/relay/{room}",
		"/v1/relay/abc/tv":         "/v1/relay/{room}/tv",
		"/i/K7Q3X":                 "/i/{code}",
		"/i/K7Q3X/armeabi-v7a":     "/i/{code}/armeabi-v7a",
		"/v1/app/CapyTV-64bit.apk": "/v1/app/CapyTV-64bit.apk",
		"/companion":               "/companion",
		// Paths the server redirects to their clean form, or takes in capitals
		"/i//K7Q3X":            "/i/{code}",
		"/i/./K7Q3X":           "/i/{code}",
		"//i/K7Q3X":            "/i/{code}",
		"/I/K7Q3X":             "/i/{code}",
		"/i/K7Q3X/":            "/i/{code}",
		"/I/K7Q3X/ARM64-V8A":   "/i/{code}/arm64-v8a",
		"/i/x/K7Q3X":           "/i/{code}/...",
		"/i/K7Q3X/universal/x": "/i/{code}/...",
		"/v1/relay//abc/tv":    "/v1/relay/{room}/tv",
		"//v1/items":           "//v1/items",
		// What would write lines of its own, or paint the terminal
		"/x\n2026/12/29 00:00:00 DELETE /v1/account 204 1ms": "/x%0A2026/12/29%2000:00:00%20DELETE%20/v1/account%20204%201ms",
		"/v1/relay/abc/tv\x1b[2J\n":                          "/v1/relay/{room}/tv%1B%5B2j%0A",
		"/i/K7Q3X\n/x\n":                                     "/i/{code}/...",
	} {
		if got := logPath(path); got != want {
			t.Errorf("%s: got %s, want %s", path, got, want)
		}
	}
}

func TestTheFolderOfTheAppsReleasesIsThereToCopyInto(t *testing.T) {
	data := t.TempDir()
	made := func(want string) {
		t.Helper()
		if st, err := os.Stat(want); err != nil || !st.IsDir() {
			t.Errorf("%s is not there: %v", want, err)
		}
	}
	t.Setenv("APP_DIR", "")
	if got, want := appFolder(filepath.Join(data, "sync.db")), filepath.Join(data, "app"); got != want {
		t.Errorf("got %s, want %s", got, want)
	}
	made(filepath.Join(data, "app"))
	if got := appFolder(":memory:"); got != "" {
		t.Errorf("with nothing kept: got %s, want none", got)
	}
	t.Setenv("APP_DIR", filepath.Join(data, "elsewhere", "apks"))
	appFolder(filepath.Join(data, "sync.db"))
	made(filepath.Join(data, "elsewhere", "apks"))
}

// Compose reads .env only for what docker-compose.yml names: a setting left out of it would be
// ignored without a word.
func TestComposePassesEverySettingOn(t *testing.T) {
	read := func(name string) string {
		raw, err := os.ReadFile(name)
		if err != nil {
			t.Fatal(err)
		}
		return string(raw)
	}
	compose, example := read("docker-compose.yml"), read(".env.example")
	// Where it listens and keeps its data is the image's, as is being behind Caddy
	image := map[string]bool{"PORT": true, "HOST": true, "DATA": true, "APP_DIR": true, "TRUST_PROXY": true}
	names := regexp.MustCompile(`(?:env|number|truthy|os\.Getenv)\("([A-Z_]+)"`).FindAllStringSubmatch(read("main.go"), -1)
	if len(names) < 15 {
		t.Fatalf("only %d settings found in main.go", len(names))
	}
	for _, m := range names {
		if image[m[1]] {
			continue
		}
		if !strings.Contains(compose, m[1]+": ") || !strings.Contains(compose, "${"+m[1]) {
			t.Errorf("docker-compose.yml does not pass %s on", m[1])
		}
		if !strings.Contains(example, m[1]+"=") {
			t.Errorf(".env.example does not have %s", m[1])
		}
	}
}
