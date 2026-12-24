package main

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"encoding/base64"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/golang-jwt/jwt/v5"
)

func TestFrames(t *testing.T) {
	good := message{"0d680422-5414-49a3-a923-c7c67c4d471b", base64.StdEncoding.EncodeToString(make([]byte, 56))}
	if !validPacket("/v1/action", packet{Updates: []message{good}}) || !validPacket("/v1/sync", packet{Alert: true, Frame: good.Box}) {
		t.Fatal("valid envelope")
	}
	for _, bad := range []packet{{}, {Frame: good.Box, Updates: []message{good}}, {Updates: []message{good, good}}, {Updates: []message{{good.ID, "raw"}}}, {Updates: []message{{"foo", good.Box}}}} {
		if validPacket("/v1/action", bad) {
			t.Fatal("invalid action")
		}
	}
	if validPacket("/v1/push", packet{Device: "bad-token"}) || validPacket("/v1/sync", packet{Alert: true}) || validPacket("/v1/sync", packet{Frame: strings.Repeat("A", 200000)}) {
		t.Fatal("invalid metadata")
	}
	a := randomToken()
	if a == randomToken() || !validToken(a) || validToken(a+"\n") || validToken("") || validToken(a+"=") {
		t.Fatal("invalid account token")
	}
}
func TestRouter(t *testing.T) {
	handler := (&relay{}).routes()
	for _, tc := range []struct {
		method, path string
		status       int
	}{
		{"POST", "/v1/action", 401}, {"POST", "/v1/claim", 401}, {"POST", "/v1/enroll", 404}, {"GET", "/v1/action", 405}, {"GET", "/v1/snapshot?token=no", 401}, {"GET", "/debug/pprof/", 404},
	} {
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, httptest.NewRequest(tc.method, tc.path, nil))
		if w.Code != tc.status {
			t.Fatalf("%s status %d", tc.path, w.Code)
		}
	}
}
func TestPushProvider(t *testing.T) {
	key, _ := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	mock := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		raw, err := io.ReadAll(r.Body)
		if err != nil || r.Header.Get("apns-topic") != appTopic || r.Header.Get("apns-push-type") != "alert" || !strings.Contains(string(raw), "content-available") || strings.Contains(string(raw), "secret-project") {
			t.Error("push contract")
		}
		signed := strings.TrimPrefix(r.Header.Get("authorization"), "bearer ")
		tok, err := jwt.Parse(signed, func(*jwt.Token) (any, error) { return &key.PublicKey, nil }, jwt.WithValidMethods([]string{"ES256"}), jwt.WithIssuer("TestTeam"))
		if err != nil || !tok.Valid || tok.Header["kid"] != "TestKey" {
			t.Error("push authorization")
		}
		w.WriteHeader(200)
	}))
	defer mock.Close()
	p := pushProvider{client: mock.Client(), endpoint: mock.URL, team: "TestTeam", keyID: "TestKey", key: key}
	if code, err := p.send(context.Background(), strings.Repeat("a", 64)); code != 200 || err != nil {
		t.Fatal("mock push rejected")
	}
}
