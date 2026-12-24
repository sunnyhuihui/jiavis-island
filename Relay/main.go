// The relay only stores short-lived sealed frames. There is no remote login,
// registration, debugging, file, or shell endpoint.
package main

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"database/sql"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"time"

	"github.com/go-sql-driver/mysql"
	"github.com/redis/go-redis/v9"
)

const version = "0.8.0"

type relay struct {
	db    *sql.DB
	cache *redis.Client
	push  *pushProvider
}

func randomToken() string {
	b := make([]byte, 32)
	rand.Read(b)
	return base64.RawURLEncoding.EncodeToString(b)
}
func digest(s string) []byte {
	b := sha256.Sum256([]byte(s))
	return b[:]
}
func validToken(s string) bool {
	b, err := base64.RawURLEncoding.Strict().DecodeString(s)
	return err == nil && len(s) == 43 && len(b) == 32
}
func mustEnv(name string) string {
	s := os.Getenv(name)
	if s == "" {
		log.Fatal("Missing setting: ", name)
	}
	return s
}
func connect() *relay {
	cfg := mysql.NewConfig()
	cfg.Net = "tcp"
	cfg.Addr = net.JoinHostPort(mustEnv("MYSQL_HOST"), mustEnv("MYSQL_PORT"))
	cfg.DBName = mustEnv("MYSQL_DATABASE")
	cfg.User = mustEnv("MYSQL_USER")
	cfg.Passwd = mustEnv("MYSQL_PASSWORD")
	if cfg.DBName != "jarvisisland" || cfg.User != "jarvisisland" || mustEnv("REDIS_PREFIX") != "jarvis-island:" || mustEnv("REDIS_DB") != "0" || mustEnv("REDIS_USERNAME") != "jarvis-island" {
		log.Fatal("Project data scope mismatch")
	}
	cfg.Timeout = 3 * time.Second
	cfg.ReadTimeout = 4 * time.Second
	cfg.WriteTimeout = 4 * time.Second
	connector, err := mysql.NewConnector(cfg)
	if err != nil {
		log.Fatal("Invalid database settings")
	}
	db := sql.OpenDB(connector)
	db.SetMaxOpenConns(3)
	db.SetMaxIdleConns(2)
	db.SetConnMaxLifetime(5 * time.Minute)
	c := redis.NewClient(&redis.Options{
		Addr:     net.JoinHostPort(mustEnv("REDIS_HOST"), mustEnv("REDIS_PORT")),
		Username: os.Getenv("REDIS_USERNAME"), Password: mustEnv("REDIS_PASSWORD"),
		Protocol: 2, DisableIdentity: true, PoolSize: 2, MaxActiveConns: 3, MaxRetries: -1,
		DialTimeout: 2 * time.Second, ReadTimeout: 2 * time.Second, WriteTimeout: 2 * time.Second,
	})
	return &relay{db: db, cache: c, push: readPushSettings()}
}

func (s *relay) ready(ctx context.Context) bool {
	var n int
	return s.db.QueryRowContext(ctx, "SELECT COUNT(*) FROM island_links WHERE id=0").Scan(&n) == nil &&
		s.db.QueryRowContext(ctx, "SELECT COUNT(*) FROM island_actions WHERE link_id=0").Scan(&n) == nil &&
		s.cache.Ping(ctx).Err() == nil
}
func (s *relay) clean(ctx context.Context) {
	statements := []string{
		"DELETE FROM island_actions WHERE queued_at < UTC_TIMESTAMP(3) - INTERVAL 150 SECOND",
		"UPDATE island_links SET snapshot=NULL, sampled_at=NULL WHERE sampled_at < UTC_TIMESTAMP(3) - INTERVAL 90 SECOND",
		"UPDATE island_links SET invite_hash=NULL, invite_until=NULL WHERE invite_until <= UTC_TIMESTAMP(3)",
	}
	for _, q := range statements {
		if _, err := s.db.ExecContext(ctx, q); err != nil && ctx.Err() == nil {
			log.Print("Retention cleanup deferred")
		}
	}
}
func main() {
	log.SetFlags(log.LstdFlags | log.LUTC)
	if len(os.Args) == 2 && os.Args[1] == "check" {
		client := http.Client{Timeout: 4 * time.Second}
		res, err := client.Get("http://127.0.0.1:8080/healthz")
		if err != nil || res.StatusCode != 200 {
			os.Exit(1)
		}
		res.Body.Close()
		return
	}
	s := connect()
	if s.push != nil {
		s.push.db = s.db
	}
	defer s.db.Close()
	defer s.cache.Close()
	ctx, cancel := signal.NotifyContext(context.Background(), syscall.SIGTERM, os.Interrupt)
	defer cancel()
	if len(os.Args) > 1 {
		// Admin commands are container-local. Never pass a token in argv.
		switch os.Args[1] {
		case "enroll":
			if info, err := os.Stdout.Stat(); err != nil || info.Mode()&os.ModeCharDevice != 0 {
				log.Fatal("Redirect the profile to a private file")
			}
			secret := randomToken()
			if _, err := s.db.ExecContext(ctx, "INSERT INTO island_links (mac_hash) VALUES (?)", digest(secret)); err != nil {
				log.Fatal("Cannot provision Mac")
			}
			json.NewEncoder(os.Stdout).Encode(map[string]string{"credential": secret})
		case "revoke":
			raw, _ := io.ReadAll(io.LimitReader(os.Stdin, 4096))
			var input struct{ Credential string }
			if json.Unmarshal(raw, &input) != nil || !validToken(input.Credential) {
				log.Fatal("Invalid profile")
			}
			res, err := s.db.ExecContext(ctx, "DELETE FROM island_links WHERE mac_hash=?", digest(input.Credential))
			if err != nil {
				log.Fatal("Cannot revoke")
			}
			if n, _ := res.RowsAffected(); n != 1 {
				log.Fatal("Profile not found")
			}
		default:
			log.Fatal("Unknown admin action")
		}
		return
	}
	if !s.ready(ctx) {
		log.Fatal("Project data stores unavailable or schema missing")
	}
	s.clean(ctx)
	go func() {
		timer := time.NewTicker(30 * time.Second)
		defer timer.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-timer.C:
				s.clean(ctx)
			}
		}
	}()
	srv := &http.Server{Addr: ":8080", Handler: s.routes(), ReadHeaderTimeout: 4 * time.Second, ReadTimeout: 8 * time.Second, WriteTimeout: 10 * time.Second, IdleTimeout: 45 * time.Second, MaxHeaderBytes: 8192}
	go func() {
		<-ctx.Done()
		deadline, stop := context.WithTimeout(context.Background(), 6*time.Second)
		defer stop()
		srv.Shutdown(deadline)
	}()
	log.Printf("Jarvis Island %s ready (APNs configured: %t)", version, s.push != nil)
	if err := srv.ListenAndServe(); !errors.Is(err, http.ErrServerClosed) {
		log.Fatal("HTTP listener stopped")
	}
}

func (s *relay) routes() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, r *http.Request) {
		if !s.ready(r.Context()) {
			http.Error(w, "unavailable", 503)
			return
		}
		fmt.Fprintln(w, "ok", version)
	})
	for _, path := range []string{"POST /v1/invite", "POST /v1/claim", "POST /v1/sync", "GET /v1/snapshot", "POST /v1/action", "POST /v1/push", "DELETE /v1/link"} {
		mux.HandleFunc(path, s.serve)
	}
	return mux
}
func (s *relay) serve(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("Content-Type", "application/json")
	if r.URL.RawQuery != "" || len(r.Header.Values("Authorization")) != 1 || r.Header.Get("Origin") != "" {
		w.WriteHeader(401)
		return
	}
	secret, ok := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
	if !ok || !validToken(secret) {
		w.WriteHeader(401)
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 6*time.Second)
	defer cancel()
	if status := s.limit(ctx, r); status != 0 {
		w.WriteHeader(status)
		return
	}
	var data packet
	if r.Method == "POST" {
		dec := json.NewDecoder(http.MaxBytesReader(w, r.Body, 140<<10))
		dec.DisallowUnknownFields()
		if r.Header.Get("Content-Type") != "application/json" || dec.Decode(&data) != nil || dec.Decode(new(any)) != io.EOF {
			w.WriteHeader(400)
			return
		}
	}
	result, status, err := s.exchange(ctx, r.URL.Path, secret, data)
	if err != nil {
		log.Print("Data operation unavailable: ", r.URL.Path)
		w.WriteHeader(503)
		return
	}
	if status != 200 {
		w.WriteHeader(status)
		return
	}
	out, _ := json.Marshal(result)
	if r.URL.Path == "/v1/snapshot" {
		tag := fmt.Sprintf("\"%x\"", digest(string(out))[:16])
		w.Header().Set("ETag", tag)
		if r.Header.Get("If-None-Match") == tag {
			w.WriteHeader(304)
			return
		}
	}
	w.Write(out)
}

// The private proxy overwrites X-Real-IP. Credentials are always checked in
// MySQL. Cache eviction can only reset the short-lived rate counter.
func (s *relay) limit(ctx context.Context, r *http.Request) int {
	ip := net.ParseIP(r.Header.Get("X-Real-IP"))
	if ip == nil {
		host, _, _ := net.SplitHostPort(r.RemoteAddr)
		ip = net.ParseIP(host)
	}
	group, maxCalls := "read", int64(300)
	switch r.URL.Path {
	case "/v1/invite", "/v1/claim":
		group, maxCalls = "pair", 24
	case "/v1/action":
		group, maxCalls = "write", 60
	}
	key := fmt.Sprintf("jarvis-island:rate:%s:%x:%d", group, digest(ip.String())[:12], time.Now().Unix()/60)
	if err := s.cache.SetNX(ctx, key, 0, 2*time.Minute).Err(); err != nil {
		return 503
	}
	count, err := s.cache.Incr(ctx, key).Result()
	if err != nil {
		return 503
	}
	if count > maxCalls {
		return 429
	}
	return 0
}
