-- Stage 12: Cairn-inspired Blackboard / State-Space Search tables for Swarms.
CREATE TABLE IF NOT EXISTS swarm_facts (
    swarm_id TEXT NOT NULL REFERENCES swarms(id) ON DELETE CASCADE,
    id TEXT NOT NULL CHECK(length(id) BETWEEN 1 AND 64),
    description TEXT NOT NULL CHECK(length(CAST(description AS BLOB)) BETWEEN 1 AND 16384),
    creator TEXT NOT NULL CHECK(length(creator) BETWEEN 1 AND 64),
    created_at INTEGER NOT NULL CHECK(created_at >= 0),
    PRIMARY KEY (swarm_id, id)
) STRICT;
CREATE INDEX IF NOT EXISTS swarm_facts_created ON swarm_facts(swarm_id, created_at, id);

CREATE TABLE IF NOT EXISTS swarm_intents (
    swarm_id TEXT NOT NULL REFERENCES swarms(id) ON DELETE CASCADE,
    id TEXT NOT NULL CHECK(length(id) BETWEEN 1 AND 64),
    from_facts_json TEXT NOT NULL CHECK(json_valid(from_facts_json)),
    to_fact_id TEXT CHECK(to_fact_id IS NULL OR length(to_fact_id) BETWEEN 1 AND 64),
    description TEXT NOT NULL CHECK(length(CAST(description AS BLOB)) BETWEEN 1 AND 16384),
    kind TEXT NOT NULL CHECK(kind IN ('bootstrap','explore','complete')),
    status TEXT NOT NULL CHECK(status IN ('open','running','concluded','failed','abandoned')),
    creator TEXT NOT NULL CHECK(length(creator) BETWEEN 1 AND 64),
    worker_name TEXT CHECK(worker_name IS NULL OR length(worker_name) <= 64),
    session_id TEXT CHECK(session_id IS NULL OR length(session_id) <= 128),
    created_at INTEGER NOT NULL CHECK(created_at >= 0),
    started_at INTEGER CHECK(started_at IS NULL OR started_at >= 0),
    concluded_at INTEGER CHECK(concluded_at IS NULL OR concluded_at >= 0),
    PRIMARY KEY (swarm_id, id)
) STRICT;
CREATE INDEX IF NOT EXISTS swarm_intents_status ON swarm_intents(swarm_id, status, created_at, id);

CREATE TABLE IF NOT EXISTS swarm_hints (
    swarm_id TEXT NOT NULL REFERENCES swarms(id) ON DELETE CASCADE,
    id TEXT NOT NULL CHECK(length(id) BETWEEN 1 AND 64),
    content TEXT NOT NULL CHECK(length(CAST(content AS BLOB)) BETWEEN 1 AND 16384),
    creator TEXT NOT NULL CHECK(length(creator) BETWEEN 1 AND 64),
    created_at INTEGER NOT NULL CHECK(created_at >= 0),
    PRIMARY KEY (swarm_id, id)
) STRICT;
CREATE INDEX IF NOT EXISTS swarm_hints_created ON swarm_hints(swarm_id, created_at, id);

CREATE TABLE IF NOT EXISTS swarm_reason_runs (
    swarm_id TEXT NOT NULL REFERENCES swarms(id) ON DELETE CASCADE,
    id TEXT NOT NULL CHECK(length(id) BETWEEN 1 AND 64),
    trigger_reason TEXT NOT NULL CHECK(length(CAST(trigger_reason AS BLOB)) BETWEEN 1 AND 512),
    status TEXT NOT NULL CHECK(status IN ('running','completed','failed')),
    session_id TEXT CHECK(session_id IS NULL OR length(session_id) <= 128),
    summary TEXT CHECK(summary IS NULL OR length(CAST(summary AS BLOB)) <= 16384),
    created_at INTEGER NOT NULL CHECK(created_at >= 0),
    finished_at INTEGER CHECK(finished_at IS NULL OR finished_at >= 0),
    PRIMARY KEY (swarm_id, id)
) STRICT;
CREATE INDEX IF NOT EXISTS swarm_reason_runs_status ON swarm_reason_runs(swarm_id, status, created_at, id);
