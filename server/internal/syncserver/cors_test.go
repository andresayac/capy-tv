package syncserver

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

const webOrigin = "https://capytv.dayax.net"

func TestCORSPreflight(t *testing.T) {
	for _, tc := range []struct {
		name, origin, method, headers string
		status                        int
	}{
		{"sign in", webOrigin, "POST", "content-type", http.StatusNoContent},
		{"authenticated sync", webOrigin, "PUT", "authorization, content-type", http.StatusNoContent},
		{"sign out", webOrigin, "DELETE", "Authorization", http.StatusNoContent},
		{"header case and spaces", webOrigin, "GET", " ACCEPT, Content-TYPE ", http.StatusNoContent},
		{"no extra headers", webOrigin, "HEAD", "", http.StatusNoContent},
		{"unknown origin", "https://other.example", "POST", "content-type", http.StatusForbidden},
		{"origin prefix", webOrigin + ".other.example", "POST", "content-type", http.StatusForbidden},
		{"wrong scheme", "http://capytv.dayax.net", "POST", "content-type", http.StatusForbidden},
		{"null origin", "null", "POST", "content-type", http.StatusForbidden},
		{"unknown method", webOrigin, "PATCH", "content-type", http.StatusForbidden},
		{"unknown header", webOrigin, "POST", "X-Private-Header", http.StatusForbidden},
	} {
		t.Run(tc.name, func(t *testing.T) {
			next := http.HandlerFunc(func(http.ResponseWriter, *http.Request) {
				t.Fatal("preflight reached authentication or an API handler")
			})
			req := httptest.NewRequest(http.MethodOptions, "/v1/sessions", nil)
			req.Header.Set("Origin", tc.origin)
			req.Header.Set("Access-Control-Request-Method", tc.method)
			req.Header.Set("Access-Control-Request-Headers", tc.headers)
			res := httptest.NewRecorder()
			withCORS(next, []string{webOrigin}).ServeHTTP(res, req)
			if res.Code != tc.status {
				t.Fatalf("status = %d; want %d", res.Code, tc.status)
			}
			want := ""
			if tc.status == http.StatusNoContent {
				want = webOrigin
				if res.Body.Len() != 0 || res.Header().Get("Access-Control-Allow-Methods") == "" || res.Header().Get("Access-Control-Allow-Headers") == "" {
					t.Fatal("allowed preflight needs methods, headers and an empty body")
				}
			}
			if got := res.Header().Get("Access-Control-Allow-Origin"); got != want {
				t.Fatalf("allowed origin = %q; want %q", got, want)
			}
			vary := strings.Join(res.Header().Values("Vary"), ",")
			for _, header := range []string{"Origin", "Access-Control-Request-Method", "Access-Control-Request-Headers"} {
				if !strings.Contains(vary, header) {
					t.Errorf("preflight Vary missing %s", header)
				}
			}
			if res.Header().Get("Access-Control-Allow-Credentials") != "" {
				t.Fatal("cookie credentials must not be enabled")
			}
		})
	}
}

func TestCORSActualResponses(t *testing.T) {
	for _, tc := range []struct {
		name, origin, path, allowed string
		origins                     []string
	}{
		{"allowed", webOrigin, "/v1/items", webOrigin, []string{webOrigin}},
		{"multiple origins", "https://second.example", "/v1/items", "https://second.example", []string{webOrigin, " https://second.example "}},
		{"native", "", "/v1/items", "", []string{webOrigin}},
		{"foreign", "https://other.example", "/v1/items", "", []string{webOrigin}},
		{"disabled", webOrigin, "/v1/items", "", nil},
		{"wildcard ignored", webOrigin, "/v1/items", "", []string{"*"}},
		{"null ignored", "null", "/v1/items", "", []string{"null"}},
		{"companion not shared", webOrigin, "/companion", "", []string{webOrigin}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			calls := 0
			next := http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
				calls++
				w.WriteHeader(http.StatusUnauthorized)
			})
			req := httptest.NewRequest(http.MethodGet, tc.path, nil)
			req.Header.Set("Origin", tc.origin)
			res := httptest.NewRecorder()
			withCORS(next, tc.origins).ServeHTTP(res, req)
			if calls != 1 || res.Code != http.StatusUnauthorized {
				t.Fatal("CORS must preserve API authentication and error responses")
			}
			if got := res.Header().Get("Access-Control-Allow-Origin"); got != tc.allowed {
				t.Fatalf("allowed origin = %q; want %q", got, tc.allowed)
			}
			date := ""
			if tc.allowed != "" {
				date = "Date"
			}
			if got := res.Header().Get("Access-Control-Expose-Headers"); got != date {
				t.Fatalf("exposed headers = %q; want %q", got, date)
			}
		})
	}
}

func TestCORSAPIAuthentication(t *testing.T) {
	s := startWith(t, Config{CORSOrigins: []string{webOrigin}, SignInsPerMinute: 1})
	// Preflights must not consume sign-in attempts, require a token or create a session.
	for range 3 {
		req := httptest.NewRequest(http.MethodOptions, "/v1/sessions", nil)
		req.Header.Set("Origin", webOrigin)
		req.Header.Set("Access-Control-Request-Method", "POST")
		req.Header.Set("Access-Control-Request-Headers", "Content-Type")
		res := httptest.NewRecorder()
		s.api.Handler().ServeHTTP(res, req)
		if res.Code != http.StatusNoContent {
			t.Fatalf("preflight = %d", res.Code)
		}
	}
	token := s.signUp("browser@example.com")
	status, _ := s.call("GET", "/v1/items", nil, "", "Origin", webOrigin)
	if status != http.StatusUnauthorized {
		t.Fatalf("unauthenticated browser = %d", status)
	}
	status, _ = s.call("GET", "/v1/items", nil, token, "Origin", webOrigin)
	if status != http.StatusOK {
		t.Fatalf("authenticated browser = %d", status)
	}
}
