CREATE TABLE IF NOT EXISTS benchmark_users (
    id SERIAL PRIMARY KEY,
    name VARCHAR(255) NOT NULL,
    active BOOLEAN NOT NULL DEFAULT true,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS benchmark_roles (
    id SERIAL PRIMARY KEY,
    user_id INTEGER NOT NULL REFERENCES benchmark_users(id) ON DELETE CASCADE,
    role_name VARCHAR(64) NOT NULL
);

CREATE TABLE IF NOT EXISTS benchmark_items (
    id SERIAL PRIMARY KEY,
    user_id INTEGER NOT NULL REFERENCES benchmark_users(id) ON DELETE CASCADE,
    title VARCHAR(255) NOT NULL,
    body TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_benchmark_roles_user_id ON benchmark_roles(user_id);
CREATE INDEX IF NOT EXISTS idx_benchmark_items_user_id ON benchmark_items(user_id);

INSERT INTO benchmark_users (id, name, active)
VALUES (1, 'Benchmark', true)
ON CONFLICT (id) DO NOTHING;

INSERT INTO benchmark_roles (user_id, role_name)
SELECT 1, unnest(ARRAY['admin', 'user']::varchar[])
WHERE NOT EXISTS (SELECT 1 FROM benchmark_roles WHERE user_id = 1);

INSERT INTO benchmark_items (user_id, title, body)
SELECT 1, 'Sample', 'Benchmark seed item'
WHERE NOT EXISTS (SELECT 1 FROM benchmark_items WHERE user_id = 1);
