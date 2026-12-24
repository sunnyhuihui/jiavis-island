package main

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"database/sql"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"strings"
	"sync"
	"time"

	"github.com/golang-jwt/jwt/v5"
)

const appTopic = "app.jiavis.island.mobile"

type pushProvider struct {
	endpoint, team, keyID string
	key                   *ecdsa.PrivateKey
	mu                    sync.Mutex
	cached                string
	issued                time.Time
	client                *http.Client
	slots                 chan struct{}
	db                    *sql.DB
}

func readPushSettings() *pushProvider {
	file := os.Getenv("APNS_KEY_PATH")
	if file == "" {
		return nil
	}
	pem, err := os.ReadFile(file)
	if err != nil {
		log.Fatal("APNs key file unavailable")
	}
	key, err := jwt.ParseECPrivateKeyFromPEM(pem)
	if err != nil || key.Curve != elliptic.P256() {
		log.Fatal("APNs key file invalid")
	}
	var endpoint string
	switch mustEnv("APNS_ENV") {
	case "sandbox":
		endpoint = "https://api.sandbox.push.apple.com"
	case "production":
		endpoint = "https://api.push.apple.com"
	default:
		log.Fatal("Invalid APNs environment")
	}
	return &pushProvider{endpoint: endpoint, key: key, team: mustEnv("APNS_TEAM"), keyID: mustEnv("APNS_KEY_ID"),
		client: &http.Client{Timeout: 6 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }},
		slots:  make(chan struct{}, 4)}
}
func (p *pushProvider) authorization() (string, error) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.cached != "" && time.Since(p.issued) < 45*time.Minute {
		return p.cached, nil
	}
	now := time.Now()
	t := jwt.NewWithClaims(jwt.SigningMethodES256, jwt.RegisteredClaims{Issuer: p.team, IssuedAt: jwt.NewNumericDate(now)})
	t.Header["kid"] = p.keyID
	signed, err := t.SignedString(p.key)
	if err == nil {
		p.issued = now
		p.cached = signed
	}
	return signed, err
}

// Apple gets a generic alert, never a project, action, or phone credential.
// The phone must fetch the current authenticated frame to act.
func (p *pushProvider) send(ctx context.Context, device string) (int, error) {
	auth, err := p.authorization()
	if err != nil {
		return 0, err
	}
	body, _ := json.Marshal(map[string]any{"aps": map[string]any{"alert": map[string]string{"title": "Jarvis", "body": "Mac 上有新进展，轻点查看。"}, "sound": "default", "content-available": 1, "thread-id": "jarvis-island"}})
	request, err := http.NewRequestWithContext(ctx, "POST", p.endpoint+"/3/device/"+device, strings.NewReader(string(body)))
	if err != nil {
		return 0, err
	}
	request.Header.Set("authorization", "bearer "+auth)
	request.Header.Set("apns-topic", appTopic)
	request.Header.Set("apns-push-type", "alert")
	request.Header.Set("apns-priority", "10")
	request.Header.Set("apns-expiration", fmt.Sprint(time.Now().Add(60*time.Second).Unix()))
	request.Header.Set("apns-collapse-id", "jarvis-inbox")
	res, err := p.client.Do(request)
	if err != nil {
		return 0, err
	}
	defer res.Body.Close()
	io.Copy(io.Discard, io.LimitReader(res.Body, 4096))
	return res.StatusCode, nil
}
func (p *pushProvider) enqueue(id int64, device string) {
	select {
	case p.slots <- struct{}{}:
	default:
		log.Print("Push busy, pull available")
		return
	}
	go func() {
		defer func() { <-p.slots }()
		ctx, cancel := context.WithTimeout(context.Background(), 8*time.Second)
		defer cancel()
		code, err := p.send(ctx, device)
		if err != nil || code != 200 {
			log.Printf("Push status %d, pull available", code)
		}
		if code == 410 {
			p.db.ExecContext(ctx, "UPDATE island_links SET phone_push=NULL WHERE id=? AND phone_push=?", id, device)
		}
	}()
}
