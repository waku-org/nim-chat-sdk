    -- will only exist one row in the table
    CREATE TABLE IF NOT EXISTS bucket_state (
      id INTEGER PRIMARY KEY,
      budget INTEGER NOT NULL,
      budget_cap INTEGER NOT NULL,
      last_time_full_seconds INTEGER NOT NULL
    )