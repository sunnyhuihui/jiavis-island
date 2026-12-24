-- Run only in jarvisisland with the short-lived migration account.
CREATE TABLE IF NOT EXISTS island_links (
    id BIGINT UNSIGNED PRIMARY KEY AUTO_INCREMENT,
    mac_hash BINARY(32) UNIQUE NOT NULL,
    invite_hash BINARY(32) UNIQUE,
    invite_until DATETIME(3),
    phone_hash BINARY(32) UNIQUE,
    phone_push VARBINARY(256),
    snapshot MEDIUMBLOB,
    sampled_at DATETIME(3),
    created_at DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3)
) ENGINE=InnoDB;

CREATE TABLE IF NOT EXISTS island_actions (
    link_id BIGINT UNSIGNED NOT NULL,
    action_id CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
    envelope BLOB NOT NULL,
    receipt BLOB,
    queued_at DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
    PRIMARY KEY (link_id, action_id),
    INDEX (queued_at),
    FOREIGN KEY (link_id) REFERENCES island_links(id) ON DELETE CASCADE
) ENGINE=InnoDB;
