-- 독립을 향한 레이스 / 전용 새 Supabase 프로젝트에서만 실행할 것
-- 다른 프로젝트에 설치하지 마세요. 기존 자료를 지우는 SQL은 포함하지 않았습니다.
CREATE TABLE questions (
  id smallint PRIMARY KEY,
  topic text NOT NULL,
  prompt text NOT NULL,
  options text[] NOT NULL CHECK (cardinality(options) = 4)
);
CREATE TABLE question_keys (
  question_id smallint PRIMARY KEY REFERENCES questions(id) ON DELETE CASCADE,
  correct_index smallint NOT NULL CHECK (correct_index BETWEEN 1 AND 4),
  explanation text NOT NULL
);
CREATE TABLE rooms (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  code text NOT NULL CHECK (code ~ '^[0-9]{4}$'),
  status text NOT NULL DEFAULT 'waiting' CHECK (status IN ('waiting','playing','ended')),
  question_ids smallint[] NOT NULL CHECK (cardinality(question_ids) BETWEEN 4 AND 20),
  duration_sec int NOT NULL CHECK (duration_sec IN (60,120,180)),
  bonus_on boolean NOT NULL DEFAULT true,
  blind boolean NOT NULL DEFAULT false,
  golden_until timestamptz,
  started_at timestamptz,
  ends_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX rooms_active_code ON rooms(code) WHERE status <> 'ended';
CREATE TABLE players (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  room_id uuid NOT NULL REFERENCES rooms(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (char_length(name) BETWEEN 1 AND 10),
  avatar text NOT NULL CHECK (avatar IN ('zebra','panda','lion','tiger','koala','rabbit','bear','fox')),
  score int NOT NULL DEFAULT 0,
  correct int NOT NULL DEFAULT 0,
  bonus int NOT NULL DEFAULT 0,
  answered int NOT NULL DEFAULT 0,
  joined_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(room_id,name)
);
CREATE TABLE answers (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  room_id uuid NOT NULL REFERENCES rooms(id) ON DELETE CASCADE,
  player_id uuid NOT NULL REFERENCES players(id) ON DELETE CASCADE,
  question_id smallint NOT NULL REFERENCES questions(id),
  is_correct boolean NOT NULL,
  bonus int NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE room_secrets (
  room_id uuid PRIMARY KEY REFERENCES rooms(id) ON DELETE CASCADE,
  host_secret uuid NOT NULL DEFAULT gen_random_uuid()
);
CREATE TABLE player_secrets (
  player_id uuid PRIMARY KEY REFERENCES players(id) ON DELETE CASCADE,
  token uuid NOT NULL DEFAULT gen_random_uuid(),
  current_question_id smallint REFERENCES questions(id),
  cur_answer text,
  used_ids smallint[] NOT NULL DEFAULT '{}'::smallint[],
  locked_until timestamptz
);

-- 공개 표는 보기만 허용하고, 정답·토큰·교사 비밀 코드는 절대 공개하지 않습니다.
ALTER TABLE questions ENABLE ROW LEVEL SECURITY;
ALTER TABLE question_keys ENABLE ROW LEVEL SECURITY;
ALTER TABLE rooms ENABLE ROW LEVEL SECURITY;
ALTER TABLE players ENABLE ROW LEVEL SECURITY;
ALTER TABLE answers ENABLE ROW LEVEL SECURITY;
ALTER TABLE room_secrets ENABLE ROW LEVEL SECURITY;
ALTER TABLE player_secrets ENABLE ROW LEVEL SECURITY;
CREATE POLICY questions_read ON questions FOR SELECT TO anon USING (true);
CREATE POLICY rooms_read ON rooms FOR SELECT TO anon USING (true);
CREATE POLICY players_read ON players FOR SELECT TO anon USING (true);
CREATE POLICY answers_read ON answers FOR SELECT TO anon USING (true);
GRANT SELECT ON questions, rooms, players, answers TO anon;
REVOKE ALL ON question_keys, room_secrets, player_secrets FROM anon, authenticated;
-- Supabase Realtime: 방 상태 / 참여자 점수만 구독
ALTER PUBLICATION supabase_realtime ADD TABLE rooms, players;
