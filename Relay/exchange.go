package main

import (
	"context"
	"database/sql"
	"encoding/base64"
	"errors"
	"regexp"
	"strings"
)

type packet struct {
	Frame   string    `json:"frame,omitempty"`
	Alert   bool      `json:"alert,omitempty"`
	Updates []message `json:"updates,omitempty"`
	Device  string    `json:"device,omitempty"`
}

type message struct {
	ID  string `json:"id"`
	Box string `json:"box"`
}
type reply struct {
	Credential string    `json:"credential,omitempty"`
	Paired     bool      `json:"paired"`
	Push       bool      `json:"push"`
	Frame      string    `json:"frame,omitempty"`
	Updates    []message `json:"updates"`
}

var uuid = regexp.MustCompile("^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$")
var deviceToken = regexp.MustCompile("^[0-9a-f]{32,256}$")

func sealed(s string, limit int) bool {
	if len(s) > limit || len(s) < 40 || strings.ContainsAny(s, "\r\n") {
		return false
	}
	b, err := base64.StdEncoding.Strict().DecodeString(s)
	return err == nil && len(b) > 28
}
func validPacket(path string, p packet) bool {
	if len(p.Updates) > 8 {
		return false
	}
	for _, item := range p.Updates {
		if !uuid.MatchString(item.ID) || !sealed(item.Box, 12288) {
			return false
		}
	}
	if path == "/v1/sync" {
		return p.Device == "" && (p.Frame == "" && !p.Alert || sealed(p.Frame, 128<<10))
	}
	if p.Frame != "" || p.Alert {
		return false
	}
	if path == "/v1/action" {
		return len(p.Updates) == 1 && p.Device == ""
	}
	if len(p.Updates) != 0 {
		return false
	}
	if path == "/v1/push" {
		return p.Device == "" || len(p.Device)%2 == 0 && deviceToken.MatchString(p.Device)
	}
	return p.Device == ""
}

// A row lock serializes pairing, revocation and delivery. A particular action
// can have at most one receipt. The clients also check direction, age and ID.
func (s *relay) exchange(ctx context.Context, path, secret string, p packet) (reply, int, error) {
	res := reply{Updates: []message{}}
	if !validPacket(path, p) {
		return res, 400, nil
	}
	tx, err := s.db.BeginTx(ctx, &sql.TxOptions{Isolation: sql.LevelReadCommitted})
	if err != nil {
		return res, 503, err
	}
	defer tx.Rollback()
	condition := "phone_hash=?"
	args := []any{digest(secret)}
	switch path {
	case "/v1/invite", "/v1/sync":
		condition = "mac_hash=?"
	case "/v1/claim":
		condition = "invite_hash=? AND invite_until>UTC_TIMESTAMP(3)"
	case "/v1/link":
		condition = "mac_hash=? OR phone_hash=?"
		args = append(args, digest(secret))
	}
	var id int64
	var push, frame []byte
	var fresh bool
	err = tx.QueryRowContext(ctx, "SELECT id,phone_hash IS NOT NULL,phone_push,IFNULL(sampled_at > UTC_TIMESTAMP(3)-INTERVAL 50 SECOND,0),snapshot FROM island_links WHERE "+condition+" FOR UPDATE", args...).Scan(&id, &res.Paired, &push, &fresh, &frame)
	if errors.Is(err, sql.ErrNoRows) {
		return res, 401, nil
	}
	if err != nil {
		return res, 503, err
	}
	res.Push = s.push != nil && len(push) > 0
	switch path {
	case "/v1/invite", "/v1/link":
		if _, err = tx.ExecContext(ctx, "DELETE FROM island_actions WHERE link_id=?", id); err != nil {
			return res, 503, err
		}
		_, err = tx.ExecContext(ctx, "UPDATE island_links SET phone_hash=NULL,phone_push=NULL,invite_hash=NULL,invite_until=NULL,sampled_at=NULL,snapshot=NULL WHERE id=?", id)
		if err == nil && path == "/v1/invite" {
			res.Credential = randomToken()
			_, err = tx.ExecContext(ctx, "UPDATE island_links SET invite_hash=?,invite_until=UTC_TIMESTAMP(3)+INTERVAL 120 SECOND WHERE id=?", digest(res.Credential), id)
		}
		res.Paired = false
		res.Push = false
	case "/v1/claim":
		res.Credential = randomToken()
		_, err = tx.ExecContext(ctx, "UPDATE island_links SET phone_hash=?,invite_hash=NULL,invite_until=NULL WHERE id=?", digest(res.Credential), id)
		res.Paired = true
	case "/v1/push":
		if s.push == nil && p.Device != "" {
			return res, 409, nil
		}
		_, err = tx.ExecContext(ctx, "UPDATE island_links SET phone_push=NULLIF(?, '') WHERE id=?", p.Device, id)
		res.Push = p.Device != ""
	case "/v1/sync":
		if !res.Paired {
			break
		}
		if p.Frame != "" {
			_, err = tx.ExecContext(ctx, "UPDATE island_links SET snapshot=?,sampled_at=UTC_TIMESTAMP(3) WHERE id=?", p.Frame, id)
			if err != nil {
				return res, 503, err
			}
		}
		for _, update := range p.Updates {
			if _, err = tx.ExecContext(ctx, "UPDATE island_actions SET receipt=? WHERE link_id=? AND action_id=? AND receipt IS NULL AND queued_at>UTC_TIMESTAMP(3)-INTERVAL 90 SECOND", update.Box, id, update.ID); err != nil {
				return res, 503, err
			}
		}
		res.Updates, err = readMessages(ctx, tx, id, "SELECT action_id,envelope FROM island_actions WHERE link_id=? AND receipt IS NULL AND queued_at>UTC_TIMESTAMP(3)-INTERVAL 60 SECOND ORDER BY queued_at LIMIT 8")
	case "/v1/snapshot":
		if fresh {
			res.Frame = string(frame)
		}
		res.Updates, err = readMessages(ctx, tx, id, "SELECT action_id,receipt FROM island_actions WHERE link_id=? AND receipt IS NOT NULL AND queued_at>UTC_TIMESTAMP(3)-INTERVAL 120 SECOND ORDER BY queued_at DESC LIMIT 12")
	case "/v1/action":
		if !fresh {
			return res, 409, nil
		}
		msg := p.Updates[0]
		var count int
		if err = tx.QueryRowContext(ctx, "SELECT COUNT(*) FROM island_actions WHERE link_id=? AND queued_at>UTC_TIMESTAMP(3)-INTERVAL 60 SECOND AND receipt IS NULL", id).Scan(&count); err != nil {
			return res, 503, err
		}
		if count >= 8 {
			return res, 429, nil
		}
		_, err = tx.ExecContext(ctx, "INSERT INTO island_actions (link_id,action_id,envelope,queued_at) VALUES (?,?,?,UTC_TIMESTAMP(3)) ON DUPLICATE KEY UPDATE action_id=action_id", id, msg.ID, msg.Box)
	default:
		return res, 404, nil
	}
	if err != nil {
		return res, 503, err
	}
	if err = tx.Commit(); err != nil {
		return res, 503, err
	}
	if path == "/v1/sync" && res.Paired && res.Push && p.Alert && p.Frame != string(frame) {
		s.push.enqueue(id, string(push))
	}
	return res, 200, nil
}
func readMessages(ctx context.Context, tx *sql.Tx, id int64, query string) ([]message, error) {
	rows, err := tx.QueryContext(ctx, query, id)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	items := []message{}
	for rows.Next() {
		var m message
		if err = rows.Scan(&m.ID, &m.Box); err != nil {
			return nil, err
		}
		items = append(items, m)
	}
	return items, rows.Err()
}
