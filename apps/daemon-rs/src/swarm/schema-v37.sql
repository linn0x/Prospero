-- Stage 11: Native multi-agent Swarm engine tables (swarms, channels, members, posts).
CREATE TABLE IF NOT EXISTS swarms (
    id TEXT PRIMARY KEY CHECK(length(id) BETWEEN 1 AND 128),
    title TEXT NOT NULL CHECK(length(CAST(title AS BLOB)) BETWEEN 1 AND 512),
    goal TEXT NOT NULL CHECK(length(CAST(goal AS BLOB)) BETWEEN 1 AND 8192),
    workspace TEXT NOT NULL CHECK(length(CAST(workspace AS BLOB)) BETWEEN 1 AND 4096),
    status TEXT NOT NULL CHECK(status IN ('active','completed','archived')),
    coordinator_session_id TEXT NOT NULL CHECK(length(coordinator_session_id) BETWEEN 1 AND 128),
    overview_json TEXT NOT NULL DEFAULT '{"goalTitle":"","goalLine":"","tasks":{},"threads":[]}' CHECK(json_valid(overview_json)),
    next_seq INTEGER NOT NULL DEFAULT 0 CHECK(next_seq >= 0),
    created_at INTEGER NOT NULL CHECK(created_at >= 0),
    updated_at INTEGER NOT NULL CHECK(updated_at >= 0)
) STRICT;
CREATE INDEX IF NOT EXISTS swarms_updated ON swarms(updated_at DESC, id DESC);

CREATE TABLE IF NOT EXISTS swarm_channels (
    swarm_id TEXT NOT NULL REFERENCES swarms(id) ON DELETE CASCADE,
    name TEXT NOT NULL CHECK(length(name) BETWEEN 1 AND 64),
    topic TEXT NOT NULL DEFAULT '' CHECK(length(CAST(topic AS BLOB)) <= 1024),
    created_by TEXT NOT NULL CHECK(length(created_by) BETWEEN 1 AND 64),
    archived INTEGER NOT NULL DEFAULT 0 CHECK(archived IN (0,1)),
    created_at INTEGER NOT NULL CHECK(created_at >= 0),
    PRIMARY KEY (swarm_id, name)
) STRICT;

CREATE TABLE IF NOT EXISTS swarm_members (
    swarm_id TEXT NOT NULL REFERENCES swarms(id) ON DELETE CASCADE,
    name TEXT NOT NULL CHECK(length(name) BETWEEN 1 AND 64),
    role TEXT NOT NULL CHECK(role IN ('coordinator','worker')),
    added_by TEXT NOT NULL CHECK(length(added_by) BETWEEN 1 AND 64),
    group_name TEXT CHECK(group_name IS NULL OR length(group_name) BETWEEN 1 AND 64),
    session_id TEXT NOT NULL CHECK(length(session_id) BETWEEN 1 AND 128),
    agent TEXT NOT NULL CHECK(agent IN ('claude','codex','deepseek','opencode','pi','agy')),
    account_id TEXT CHECK(account_id IS NULL OR length(account_id) <= 128),
    model TEXT CHECK(model IS NULL OR length(model) <= 300),
    effort TEXT CHECK(effort IS NULL OR length(effort) <= 80),
    workspace_mode TEXT NOT NULL CHECK(workspace_mode IN ('inherit','share','branch')),
    workspace_path TEXT NOT NULL CHECK(length(CAST(workspace_path AS BLOB)) BETWEEN 1 AND 4096),
    worktree_asset_id TEXT CHECK(worktree_asset_id IS NULL OR length(worktree_asset_id) <= 128),
    channels_json TEXT NOT NULL DEFAULT '["main"]' CHECK(json_valid(channels_json)),
    state TEXT NOT NULL CHECK(state IN ('working','waiting','stopped','killed')),
    last_seen_seq INTEGER NOT NULL DEFAULT 0 CHECK(last_seen_seq >= 0),
    created_at INTEGER NOT NULL CHECK(created_at >= 0),
    updated_at INTEGER NOT NULL CHECK(updated_at >= 0),
    killed_at INTEGER CHECK(killed_at IS NULL OR killed_at >= 0),
    PRIMARY KEY (swarm_id, name)
) STRICT;
CREATE INDEX IF NOT EXISTS swarm_members_session ON swarm_members(session_id);
CREATE INDEX IF NOT EXISTS swarm_members_group ON swarm_members(swarm_id, group_name);

CREATE TABLE IF NOT EXISTS swarm_posts (
    swarm_id TEXT NOT NULL REFERENCES swarms(id) ON DELETE CASCADE,
    seq INTEGER NOT NULL CHECK(seq > 0),
    channel TEXT NOT NULL CHECK(length(channel) BETWEEN 1 AND 64),
    author TEXT NOT NULL CHECK(length(author) BETWEEN 1 AND 64),
    kind TEXT NOT NULL CHECK(kind IN ('post','brief','status','done','model_switch','system')),
    body TEXT NOT NULL CHECK(length(CAST(body AS BLOB)) BETWEEN 1 AND 65536),
    mentions_json TEXT NOT NULL DEFAULT '[]' CHECK(json_valid(mentions_json)),
    screenshots_json TEXT NOT NULL DEFAULT '[]' CHECK(json_valid(screenshots_json)),
    created_at INTEGER NOT NULL CHECK(created_at >= 0),
    PRIMARY KEY (swarm_id, seq)
) STRICT;
CREATE INDEX IF NOT EXISTS swarm_posts_channel ON swarm_posts(swarm_id, channel, seq);
CREATE INDEX IF NOT EXISTS swarm_posts_seq ON swarm_posts(swarm_id, seq);
