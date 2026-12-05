CREATE TABLE users (
  id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  identifier          TEXT NOT NULL UNIQUE,
  identifier_type     TEXT NOT NULL CHECK (identifier_type IN ('phone', 'email')),
  password_hash       TEXT NOT NULL,
  name                TEXT NOT NULL,
  language            TEXT NOT NULL DEFAULT 'km' CHECK (language IN ('km', 'en')),
  birth_year          INTEGER,
  sex                 TEXT CHECK (sex IN ('male', 'female')),
  chronic_conditions  TEXT NOT NULL DEFAULT '',
  allergies           TEXT NOT NULL DEFAULT '',
  medications         TEXT NOT NULL DEFAULT '',
  accepted_terms_at   TIMESTAMPTZ NOT NULL,
  created_at          TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE consultations (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id         UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  title           TEXT NOT NULL DEFAULT '',
  status          TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'assessed')),
  urgency         TEXT CHECK (urgency IN ('emergency', 'urgent', 'soon', 'self_care')),
  -- Patient profile as it was when the consultation started. Sent to the model
  -- with the first message so later profile edits don't rewrite history.
  intake_context  TEXT NOT NULL DEFAULT '',
  created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX consultations_user_idx ON consultations (user_id, updated_at DESC);

CREATE TABLE messages (
  id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  consultation_id  UUID NOT NULL REFERENCES consultations(id) ON DELETE CASCADE,
  role             TEXT NOT NULL CHECK (role IN ('user', 'assistant')),
  text             TEXT NOT NULL,
  -- Assistant messages only: the full structured reply.
  payload          JSONB,
  seq              BIGSERIAL,
  created_at       TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX messages_consultation_idx ON messages (consultation_id, seq);

CREATE TABLE images (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  message_id  UUID NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
  user_id     UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  media_type  TEXT NOT NULL,
  file_name   TEXT NOT NULL,
  bytes       INTEGER NOT NULL,
  position    INTEGER NOT NULL DEFAULT 0,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX images_message_idx ON images (message_id, position);
CREATE INDEX images_user_idx ON images (user_id);
