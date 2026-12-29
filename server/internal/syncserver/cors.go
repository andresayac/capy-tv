package syncserver

import (
	"net/http"
	"strings"
)

// withCORS grants browser access to API routes only, before authentication. A preflight carries
// neither the sign-in body nor a bearer token. Native clients send no Origin and stay unchanged.
// This is a browser read policy, not authentication: every actual request still reaches the API.
func withCORS(next http.Handler, origins []string) http.Handler {
	allowed := make(map[string]bool, len(origins))
	for _, origin := range origins {
		origin = strings.TrimSpace(origin)
		if origin != "" && origin != "*" && origin != "null" {
			allowed[origin] = true
		}
	}
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !strings.HasPrefix(r.URL.Path, "/v1/") {
			next.ServeHTTP(w, r)
			return
		}
		// Also vary responses to clients without Origin: a cached native response must not be
		// served to an allowed browser without its CORS headers (or the other way around).
		w.Header().Add("Vary", "Origin")
		origin := r.Header.Get("Origin")
		preflight := r.Method == http.MethodOptions && origin != "" && r.Header.Get("Access-Control-Request-Method") != ""
		if preflight {
			w.Header().Add("Vary", "Access-Control-Request-Method")
			w.Header().Add("Vary", "Access-Control-Request-Headers")
		}
		if !allowed[origin] {
			if preflight {
				http.Error(w, "origin not allowed", http.StatusForbidden)
				return
			}
			next.ServeHTTP(w, r)
			return
		}
		if preflight {
			switch r.Header.Get("Access-Control-Request-Method") {
			case http.MethodGet, http.MethodHead, http.MethodPost, http.MethodPut, http.MethodDelete:
			default:
				http.Error(w, "method not allowed", http.StatusForbidden)
				return
			}
			for _, header := range strings.Split(r.Header.Get("Access-Control-Request-Headers"), ",") {
				switch strings.ToLower(strings.TrimSpace(header)) {
				case "", "authorization", "content-type", "accept":
				default:
					http.Error(w, "header not allowed", http.StatusForbidden)
					return
				}
			}
			w.Header().Set("Access-Control-Allow-Origin", origin)
			w.Header().Set("Access-Control-Allow-Methods", "GET, HEAD, POST, PUT, DELETE")
			w.Header().Set("Access-Control-Allow-Headers", "Authorization, Content-Type, Accept")
			w.Header().Set("Access-Control-Max-Age", "600")
			w.WriteHeader(http.StatusNoContent)
			return
		}
		// Set this before the handler, including on 401/403/429 responses: the browser needs
		// to read those errors to tell an expired session from a network failure.
		w.Header().Set("Access-Control-Allow-Origin", origin)
		// A browser hides it otherwise: the web app tells by it what the server's clock says
		w.Header().Set("Access-Control-Expose-Headers", "Date")
		next.ServeHTTP(w, r)
	})
}
