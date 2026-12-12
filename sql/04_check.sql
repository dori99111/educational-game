-- 01~03 파일 설치 후 조회용 점검: 데이터 삭제/변경 없음
SELECT '공개 문제 20개' AS check_name, count(*)::text AS result FROM questions
UNION ALL SELECT '정답 20개(관리자 확인)',count(*)::text FROM question_keys
UNION ALL SELECT '실시간 테이블 등록',count(*)::text FROM pg_publication_tables WHERE pubname='supabase_realtime' AND schemaname='public' AND tablename IN ('rooms','players');
SELECT proname AS available_rpc FROM pg_proc WHERE pronamespace='public'::regnamespace
AND proname IN ('create_room','join_room','next_question','submit_answer','start_game','end_game','set_golden','set_blind','delete_room','server_time')
ORDER BY proname;
