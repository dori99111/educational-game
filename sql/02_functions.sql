-- 실행 순서: 01_tables -> 02_functions -> 03_questions -> 04_check
-- 게임 상태와 채점은 DB가 관리합니다. 전용 신규 Supabase 프로젝트에서만 실행하세요.

CREATE OR REPLACE FUNCTION _check_host(p_room uuid,p_secret uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
BEGIN
 PERFORM 1 FROM room_secrets WHERE room_id=p_room AND host_secret=p_secret;
 IF NOT FOUND THEN RAISE EXCEPTION 'not_host'; END IF;
END $$;

-- 문제를 한 번 받으면 새로고침해도 같은 문제가 유지됩니다.
-- 정답은 player_secrets에만 저장하고 학생 브라우저에는 전달하지 않습니다.
CREATE OR REPLACE FUNCTION _make_question(p_player uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE
 v_room rooms;
 v_sec player_secrets;
 v_q questions;
 v_key question_keys;
 v_used smallint[];
 v_options jsonb;
BEGIN
 SELECT * INTO v_room FROM rooms WHERE id=(SELECT room_id FROM players WHERE id=p_player);
 SELECT * INTO v_sec FROM player_secrets WHERE player_id=p_player FOR UPDATE;
 IF v_sec.current_question_id IS NOT NULL THEN
   SELECT * INTO v_q FROM questions WHERE id=v_sec.current_question_id;
 ELSE
   v_used:=v_sec.used_ids;
   IF NOT EXISTS(SELECT 1 FROM questions WHERE id=ANY(v_room.question_ids) AND NOT (id=ANY(v_used))) THEN
      v_used:='{}'::smallint[];
   END IF;
   SELECT * INTO v_q FROM questions
      WHERE id=ANY(v_room.question_ids) AND NOT (id=ANY(v_used))
      ORDER BY random() LIMIT 1;
   IF v_q.id IS NULL THEN RAISE EXCEPTION 'no_questions'; END IF;
   SELECT * INTO v_key FROM question_keys WHERE question_id=v_q.id;
   UPDATE player_secrets SET current_question_id=v_q.id,
       cur_answer=v_key.correct_index::text, used_ids=array_append(v_used,v_q.id)
      WHERE player_id=p_player;
 END IF;
 v_options:=jsonb_build_array(
   jsonb_build_object('value','1','text',v_q.options[1]),
   jsonb_build_object('value','2','text',v_q.options[2]),
   jsonb_build_object('value','3','text',v_q.options[3]),
   jsonb_build_object('value','4','text',v_q.options[4])
 );
 RETURN jsonb_build_object('label',v_q.topic,'text',v_q.prompt,'image',null,'options',v_options);
END $$;

CREATE OR REPLACE FUNCTION server_time()
RETURNS timestamptz LANGUAGE sql STABLE SET search_path=public AS $$ SELECT now() $$;

CREATE OR REPLACE FUNCTION create_room(p_question_ids int[],p_duration int,p_bonus boolean DEFAULT true)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE v_ids smallint[]; v_room rooms; v_secret uuid; i int;
BEGIN
 SELECT ARRAY(SELECT DISTINCT x::smallint FROM unnest(p_question_ids) AS x ORDER BY x::smallint) INTO v_ids;
 IF cardinality(v_ids) NOT BETWEEN 4 AND 20 THEN RAISE EXCEPTION 'question_ids_check'; END IF;
 IF p_duration NOT IN (60,120,180) THEN RAISE EXCEPTION 'duration_check'; END IF;
 IF (SELECT count(*) FROM questions WHERE id=ANY(v_ids)) <> cardinality(v_ids) THEN RAISE EXCEPTION 'unknown_question'; END IF;
 FOR i IN 1..40 LOOP
   BEGIN
     INSERT INTO rooms (code,question_ids,duration_sec,bonus_on)
      VALUES (lpad(floor(random()*10000)::int::text,4,'0'),v_ids,p_duration,p_bonus)
      RETURNING * INTO v_room;
     EXIT;
   EXCEPTION WHEN unique_violation THEN NULL;
   END;
 END LOOP;
 IF v_room.id IS NULL THEN RAISE EXCEPTION 'no_free_code'; END IF;
 INSERT INTO room_secrets(room_id) VALUES(v_room.id) RETURNING host_secret INTO v_secret;
 RETURN jsonb_build_object('room_id',v_room.id,'code',v_room.code,
    'host_secret',v_secret,'server_now',now());
END $$;

CREATE OR REPLACE FUNCTION start_game(p_room uuid,p_secret uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE v_room rooms;
BEGIN
 PERFORM _check_host(p_room,p_secret);
 UPDATE rooms SET status='playing', started_at=now(),
    ends_at=now()+make_interval(secs=>duration_sec)
    WHERE id=p_room AND status='waiting' RETURNING * INTO v_room;
 IF NOT FOUND THEN RAISE EXCEPTION 'not_waiting'; END IF;
 RETURN jsonb_build_object('ends_at',v_room.ends_at,'server_now',now());
END $$;

CREATE OR REPLACE FUNCTION end_game(p_room uuid,p_secret uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
BEGIN
 PERFORM _check_host(p_room,p_secret);
 UPDATE rooms SET status='ended',ends_at=least(coalesce(ends_at,now()),now())
   WHERE id=p_room AND status<>'ended';
 RETURN jsonb_build_object('server_now',now());
END $$;

CREATE OR REPLACE FUNCTION set_golden(p_room uuid,p_secret uuid,p_seconds int DEFAULT 20)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE v_until timestamptz;
BEGIN
 PERFORM _check_host(p_room,p_secret);
 UPDATE rooms SET golden_until=now()+make_interval(secs=>least(greatest(p_seconds,5),60))
  WHERE id=p_room AND status='playing' RETURNING golden_until INTO v_until;
 RETURN jsonb_build_object('golden_until',v_until,'server_now',now());
END $$;

CREATE OR REPLACE FUNCTION set_blind(p_room uuid,p_secret uuid,p_on boolean)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
BEGIN
 PERFORM _check_host(p_room,p_secret);
 UPDATE rooms SET blind=p_on WHERE id=p_room;
END $$;

CREATE OR REPLACE FUNCTION delete_room(p_room uuid,p_secret uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
BEGIN
 PERFORM _check_host(p_room,p_secret);
 DELETE FROM rooms WHERE id=p_room;
END $$;

CREATE OR REPLACE FUNCTION join_room(p_code text,p_name text,p_avatar text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE v_room rooms; v_pid uuid; v_token uuid;
BEGIN
 IF char_length(trim(p_name)) NOT BETWEEN 1 AND 10 THEN RAISE EXCEPTION 'name_check'; END IF;
 IF p_avatar NOT IN ('zebra','panda','lion','tiger','koala','rabbit','bear','fox') THEN RAISE EXCEPTION 'avatar_check'; END IF;
 SELECT * INTO v_room FROM rooms WHERE code=p_code AND status<>'ended';
 IF NOT FOUND THEN RAISE EXCEPTION 'room_not_found'; END IF;
 BEGIN
   INSERT INTO players(room_id,name,avatar) VALUES(v_room.id,trim(p_name),p_avatar)
    RETURNING id INTO v_pid;
 EXCEPTION WHEN unique_violation THEN RAISE EXCEPTION 'name_taken';
 END;
 INSERT INTO player_secrets(player_id) VALUES(v_pid) RETURNING token INTO v_token;
 RETURN jsonb_build_object('player_id',v_pid,'token',v_token,
        'room_id',v_room.id,'server_now',now());
END $$;

CREATE OR REPLACE FUNCTION next_question(p_player uuid,p_token uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE v_room rooms;
BEGIN
 PERFORM 1 FROM player_secrets WHERE player_id=p_player AND token=p_token;
 IF NOT FOUND THEN RAISE EXCEPTION 'invalid_player'; END IF;
 SELECT r.* INTO v_room FROM rooms r JOIN players p ON p.room_id=r.id WHERE p.id=p_player;
 IF v_room.status<>'playing' OR now()>=v_room.ends_at THEN
   RETURN jsonb_build_object('result','closed','server_now',now());
 END IF;
 RETURN jsonb_build_object('result','ok','question',_make_question(p_player),'server_now',now());
END $$;

CREATE OR REPLACE FUNCTION submit_answer(p_player uuid,p_token uuid,p_choice text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE
 v_sec player_secrets; v_room rooms; v_me players;
 v_correct boolean; v_gain int:=0; v_bonus int:=0;
 v_total int; v_above int; v_same int; v_mine int;
 v_pct numeric; v_prob numeric; v_answer text; v_explanation text;
BEGIN
 SELECT * INTO v_sec FROM player_secrets WHERE player_id=p_player AND token=p_token FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'invalid_player'; END IF;
 SELECT r.* INTO v_room FROM rooms r JOIN players p ON p.room_id=r.id WHERE p.id=p_player;
 IF v_room.status<>'playing' OR now()>=v_room.ends_at THEN
   RETURN jsonb_build_object('result','closed','server_now',now());
 END IF;
 IF v_sec.locked_until IS NOT NULL AND now()<v_sec.locked_until THEN
   RETURN jsonb_build_object('result','wait','server_now',now());
 END IF;
 IF v_sec.cur_answer IS NULL THEN
   RETURN jsonb_build_object('result','no_question','next',_make_question(p_player),'server_now',now());
 END IF;
 IF p_choice NOT IN ('1','2','3','4') THEN RAISE EXCEPTION 'invalid_choice'; END IF;
 v_answer:=v_sec.cur_answer;
 SELECT explanation INTO v_explanation FROM question_keys WHERE question_id=v_sec.current_question_id;
 v_correct:=trim(p_choice)=v_answer;
 IF v_correct THEN
   v_gain:=CASE WHEN v_room.golden_until>now() THEN 2 ELSE 1 END;
   IF v_room.bonus_on THEN
     SELECT score INTO v_mine FROM players WHERE id=p_player;
     SELECT count(*),count(*) FILTER(WHERE score>v_mine),count(*) FILTER(WHERE score=v_mine)-1
       INTO v_total,v_above,v_same FROM players WHERE room_id=v_room.id;
     v_pct:=CASE WHEN v_total<=1 THEN .5 ELSE (v_above+v_same/2.0)/(v_total-1) END;
     v_prob:=CASE WHEN v_pct>=.67 THEN .30 WHEN v_pct>=.34 THEN .20 ELSE .10 END;
     IF random()<v_prob THEN v_bonus:=1+floor(random()*3)::int; END IF;
   END IF;
 END IF;
 UPDATE players SET score=score+v_gain+v_bonus,correct=correct+v_correct::int,
  bonus=bonus+v_bonus,answered=answered+1 WHERE id=p_player RETURNING * INTO v_me;
 INSERT INTO answers(room_id,player_id,question_id,is_correct,bonus)
  VALUES(v_room.id,p_player,v_sec.current_question_id,v_correct,v_bonus);
 UPDATE player_secrets SET current_question_id=null,cur_answer=null,
   locked_until=CASE WHEN v_correct THEN null ELSE now()+interval '1 second' END
   WHERE player_id=p_player;
 RETURN jsonb_build_object('result',CASE WHEN v_correct THEN 'correct' ELSE 'wrong' END,
   'answer',v_answer,'explanation',v_explanation,'gain',v_gain,'bonus',v_bonus,
   'score',v_me.score,'next',_make_question(p_player),'server_now',now());
END $$;

-- 공개용 RPC 권한; 내부 함수와 정답 테이블은 학생이 직접 접근하지 못합니다.
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA public FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION
 server_time(),create_room(int[],int,boolean),start_game(uuid,uuid),end_game(uuid,uuid),
 set_golden(uuid,uuid,int),set_blind(uuid,uuid,boolean),delete_room(uuid,uuid),
 join_room(text,text,text),next_question(uuid,uuid),submit_answer(uuid,uuid,text)
TO anon;
