-- v19：审核流程调整——班级初审给分并流转终审；辅导员改为环外监督（可提异议不审批）。
-- 可在已有库上重复执行：结构变更带存在性守卫，过程整体重建，不删除业务数据。
USE student_assessment;

DELIMITER $$
DROP PROCEDURE IF EXISTS sa_migrate_v19$$
CREATE PROCEDURE sa_migrate_v19()
BEGIN
    DECLARE done INT DEFAULT 0;
    DECLARE cname VARCHAR(64);
    DECLARE cur CURSOR FOR
        SELECT CONSTRAINT_NAME FROM information_schema.TABLE_CONSTRAINTS
        WHERE TABLE_SCHEMA = 'student_assessment' AND TABLE_NAME = 'review_record' AND CONSTRAINT_TYPE = 'CHECK';
    DECLARE CONTINUE HANDLER FOR NOT FOUND SET done = 1;

    SET @has_col = (SELECT COUNT(*) FROM information_schema.COLUMNS
        WHERE TABLE_SCHEMA = 'student_assessment' AND TABLE_NAME = 'application_item' AND COLUMN_NAME = 'initial_score');
    SET @sql = IF(@has_col = 0,
        'ALTER TABLE application_item ADD COLUMN initial_score DECIMAL(10,2) NULL COMMENT ''班级初审给分（初审通过时填写）'' AFTER status',
        'SELECT 1');
    PREPARE s FROM @sql; EXECUTE s; DEALLOCATE PREPARE s;

    SET @has_chk = (SELECT COUNT(*) FROM information_schema.TABLE_CONSTRAINTS
        WHERE TABLE_SCHEMA = 'student_assessment' AND TABLE_NAME = 'application_item' AND CONSTRAINT_NAME = 'chk_item_initial_score');
    SET @sql = IF(@has_chk = 0,
        'ALTER TABLE application_item ADD CONSTRAINT chk_item_initial_score CHECK (initial_score IS NULL OR initial_score >= 0)',
        'SELECT 1');
    PREPARE s FROM @sql; EXECUTE s; DEALLOCATE PREPARE s;

    -- review_record 的给分 CHECK 放宽到初审/终审通过；先移除旧 CHECK 再建命名约束。
    OPEN cur;
    drop_loop: LOOP
        FETCH cur INTO cname;
        IF done THEN LEAVE drop_loop; END IF;
        SET @sql = CONCAT('ALTER TABLE review_record DROP CHECK `', cname, '`');
        PREPARE s FROM @sql; EXECUTE s; DEALLOCATE PREPARE s;
    END LOOP;
    CLOSE cur;
    -- 存量"待复审"条目直接进入院系终审。
    UPDATE application_item SET status = 'final_pending' WHERE status = 'counselor_pending';

    -- 存量初审通过记录当时无需给分：按核定分（未终审者按申报分）回填，否则新 CHECK 拒绝历史数据。
    UPDATE review_record r JOIN application_item i ON i.item_id = r.item_id
       SET r.approved_score = COALESCE(i.final_score, i.claimed_score)
     WHERE r.stage = 'initial' AND r.decision = 'pass' AND r.approved_score IS NULL;
    UPDATE application_item i
       SET i.initial_score = COALESCE(i.final_score, i.claimed_score)
     WHERE i.initial_score IS NULL AND i.status IN ('final_pending','approved')
       AND EXISTS (SELECT 1 FROM review_record r
                   WHERE r.item_id = i.item_id AND r.stage = 'initial' AND r.decision = 'pass');
    ALTER TABLE review_record ADD CONSTRAINT chk_review_score CHECK (round_no > 0 AND
        ((stage IN ('initial','final') AND decision = 'pass' AND approved_score IS NOT NULL AND approved_score >= 0)
         OR ((stage NOT IN ('initial','final') OR decision <> 'pass') AND approved_score IS NULL)));

    CREATE TABLE IF NOT EXISTS supervision_note (
        note_id BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
        item_id BIGINT UNSIGNED NOT NULL,
        reviewer_id INT UNSIGNED NOT NULL,
        note TEXT NOT NULL,
        created_at DATETIME(6) NOT NULL DEFAULT (UTC_TIMESTAMP(6)),
        CHECK (CHAR_LENGTH(TRIM(note)) > 0),
        KEY (item_id, created_at),
        FOREIGN KEY (item_id) REFERENCES application_item(item_id),
        FOREIGN KEY (reviewer_id) REFERENCES reviewer(reviewer_id)
    ) COMMENT='辅导员监督异议（人在环外，只标记不审批）';
END$$
DELIMITER ;
CALL sa_migrate_v19();
DROP PROCEDURE sa_migrate_v19;

DELIMITER $$

DROP PROCEDURE IF EXISTS reopen_form$$
CREATE PROCEDURE reopen_form(IN p_year VARCHAR(24))
BEGIN
    DECLARE v_student VARCHAR(24);
    DECLARE v_rule INT UNSIGNED;
    DECLARE v_form BIGINT UNSIGNED;
    DECLARE v_status VARCHAR(16);
    DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
    START TRANSACTION;
    CALL lock_student_form(p_year, v_student, v_rule, v_form, v_status);
    IF v_form IS NULL OR v_status <> 'submitted' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '只有已提交表单可撤回';
    END IF;
    UPDATE application_item SET status = 'draft', final_score = NULL, initial_score = NULL
    WHERE form_id = v_form AND status <> 'withdrawn';
    UPDATE application_form SET status = 'draft', modified_at = UTC_TIMESTAMP(6) WHERE form_id = v_form;
    COMMIT;
END$$

DROP PROCEDURE IF EXISTS submit_form$$
CREATE PROCEDURE submit_form(IN p_year VARCHAR(24))
BEGIN
    DECLARE v_student VARCHAR(24);
    DECLARE v_rule INT UNSIGNED;
    DECLARE v_form BIGINT UNSIGNED;
    DECLARE v_status VARCHAR(16);
    DECLARE v_submission BIGINT UNSIGNED;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
    START TRANSACTION;
    CALL lock_student_form(p_year, v_student, v_rule, v_form, v_status);
    IF v_form IS NULL OR v_status <> 'draft' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '只能提交本人当前草稿';
    END IF;
    IF EXISTS (
        SELECT 1 FROM application_item i JOIN assessment_project p USING (project_id)
        WHERE i.form_id = v_form AND i.status = 'draft' AND p.evidence_required
        AND NOT EXISTS (SELECT 1 FROM evidence e WHERE e.item_id = i.item_id AND e.active)
    ) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '请补齐必需的证明材料';
    END IF;
    UPDATE application_item SET status = 'initial_pending', initial_score = NULL, final_score = NULL
    WHERE form_id = v_form AND status = 'draft';
    UPDATE application_form SET status = 'submitted', round_no = round_no + 1,
        submitted_at = UTC_TIMESTAMP(6), modified_at = UTC_TIMESTAMP(6)
    WHERE form_id = v_form;
    INSERT INTO submission_log(form_id, round_no, submitted_at)
    SELECT form_id, round_no, submitted_at FROM application_form WHERE form_id = v_form;
    SET v_submission = LAST_INSERT_ID();
    INSERT INTO submission_snapshot_item(submission_id, item_id, project_id, details, claimed_score, occurred_on, paper_title, is_corresponding)
    SELECT v_submission, item_id, project_id, details, claimed_score, occurred_on, paper_title, is_corresponding
    FROM application_item WHERE form_id = v_form AND status = 'initial_pending';
    COMMIT;
END$$

DROP PROCEDURE IF EXISTS review_item$$
CREATE PROCEDURE review_item(
    IN p_item BIGINT UNSIGNED, IN p_decision VARCHAR(12), IN p_opinion TEXT,
    IN p_final_score DECIMAL(10,2)
)
BEGIN
    DECLARE v_reviewer, v_round INT UNSIGNED;
    DECLARE v_stage, v_year_status VARCHAR(16);
    DECLARE v_item_status VARCHAR(24);
    DECLARE v_claim DECIMAL(10,2);
    DECLARE v_item_cap DECIMAL(10,2);
    DECLARE v_total_cap DECIMAL(10,2);
    DECLARE v_sum DECIMAL(10,2);
    DECLARE v_locked BIGINT UNSIGNED;
    DECLARE v_review BIGINT UNSIGNED;
    DECLARE v_rev TINYINT UNSIGNED;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        IF @sa_denial_reason IS NOT NULL THEN
            INSERT INTO access_denied_log(login_name, item_id, evidence_id, reason)
            VALUES (SUBSTRING_INDEX(USER(), '@', 1), @sa_denial_item, @sa_denial_evidence, @sa_denial_reason);
            SET @sa_denial_item = NULL, @sa_denial_evidence = NULL, @sa_denial_reason = NULL;
        END IF;
        RESIGNAL;
    END;
    START TRANSACTION;
    CALL lock_review_item(p_item, v_reviewer, v_stage, v_item_status, v_round, v_year_status);
    -- v19：辅导员人在环外，只监督不审批。
    IF v_stage = 'counselor' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '辅导员为监督角色，不参与审批';
    END IF;
    IF v_year_status NOT IN ('open','review') OR v_item_status <> CONCAT(v_stage, '_pending') THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '当前状态不能由该角色审核';
    END IF;
    IF p_decision IS NULL OR p_decision NOT IN ('pass','return')
       OR (p_decision = 'return' AND (p_opinion IS NULL OR CHAR_LENGTH(TRIM(p_opinion)) = 0)) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '请选择通过或驳回，驳回须填写意见';
    END IF;
    SELECT claimed_score INTO v_claim FROM application_item WHERE item_id = p_item;
    SELECT p.score_cap, p.total_cap INTO v_item_cap, v_total_cap
    FROM application_item i JOIN assessment_project p USING (project_id)
    WHERE i.item_id = p_item;
    IF p_decision = 'pass' THEN
        IF p_final_score IS NULL OR p_final_score < 0 OR p_final_score > v_claim THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '通过时须给分，且介于零与申报分之间';
        END IF;
        IF p_final_score > v_item_cap THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '给分不能超过单项封顶分';
        END IF;
    ELSEIF p_final_score IS NOT NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '只有通过时填写分数';
    END IF;
    IF v_stage = 'final' AND p_decision = 'pass' THEN
        -- 锁定同表单全部条目，串行化终审核定，防止并发终审绕过项目总上限校验
        SELECT MIN(item_id) INTO v_locked FROM application_item
        WHERE form_id = (SELECT form_id FROM application_item WHERE item_id = p_item)
        FOR UPDATE;
        -- 同表单同项目已通过条目的核定分合计 + 本次核定分不得超过项目总上限
        SELECT COALESCE(SUM(oi.final_score), 0) INTO v_sum
        FROM application_item oi
        WHERE oi.form_id = (SELECT form_id FROM application_item WHERE item_id = p_item)
          AND oi.project_id = (SELECT project_id FROM application_item WHERE item_id = p_item)
          AND oi.item_id <> p_item AND oi.status = 'approved';
        IF v_total_cap IS NOT NULL AND v_sum + p_final_score > v_total_cap THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '该项目核定分合计将超过总上限';
        END IF;
    ELSEIF p_decision <> 'pass' AND p_final_score IS NOT NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '只有通过时填写分数';
    END IF;
    -- v14 G3：同一轮同一阶段的再次决定（管理员恢复条目后）revision 取最大值 +1；
    -- 正常流程首次决定 revision=1，与旧版行为一致。
    SELECT COALESCE(MAX(revision), 0) + 1 INTO v_rev
    FROM review_record WHERE item_id = p_item AND round_no = v_round AND stage = v_stage;
    INSERT INTO review_record(item_id, reviewer_id, stage, round_no, revision, decision, opinion, approved_score)
    VALUES (p_item, v_reviewer, v_stage, v_round, v_rev, p_decision, p_opinion, p_final_score);
    SET v_review = LAST_INSERT_ID();
    IF v_stage = 'final' AND p_decision = 'pass' THEN
        UPDATE ai_review ar
        JOIN (SELECT MAX(ai_review_id) AS id FROM ai_review WHERE item_id = p_item) x
          ON ar.ai_review_id = x.id
        SET ar.status = IF(ar.suggested_score = p_final_score, 'accepted', 'overridden'),
            ar.review_id = v_review, ar.decided_at = UTC_TIMESTAMP(6);
    END IF;
    INSERT INTO review_snapshot_item(review_id, project_id, details, claimed_score, occurred_on, paper_title, is_corresponding)
    SELECT v_review, project_id, details, claimed_score, occurred_on, paper_title, is_corresponding
    FROM application_item WHERE item_id = p_item;
    INSERT INTO review_snapshot_evidence(review_id, evidence_id)
    SELECT v_review, evidence_id FROM evidence WHERE item_id = p_item AND active;
    UPDATE application_item SET
        status = CASE WHEN p_decision = 'return' THEN 'returned'
                      WHEN v_stage = 'initial' THEN 'final_pending'
                      ELSE 'approved' END,
        initial_score = CASE WHEN p_decision = 'return' THEN NULL
                             WHEN v_stage = 'initial' THEN p_final_score
                             ELSE initial_score END,
        final_score = IF(v_stage = 'final' AND p_decision = 'pass', p_final_score, NULL)
    WHERE item_id = p_item;
    COMMIT;
END$$

DROP PROCEDURE IF EXISTS read_review_item$$
CREATE PROCEDURE read_review_item(IN p_item BIGINT UNSIGNED)
BEGIN
    DECLARE v_reviewer, v_round INT UNSIGNED;
    DECLARE v_stage, v_year_status VARCHAR(16);
    DECLARE v_item_status VARCHAR(24);
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        IF @sa_denial_reason IS NOT NULL THEN
            INSERT INTO access_denied_log(login_name, item_id, evidence_id, reason)
            VALUES (SUBSTRING_INDEX(USER(), '@', 1), @sa_denial_item, @sa_denial_evidence, @sa_denial_reason);
            SET @sa_denial_item = NULL, @sa_denial_evidence = NULL, @sa_denial_reason = NULL;
        END IF;
        RESIGNAL;
    END;
    START TRANSACTION;
    CALL lock_review_item(p_item, v_reviewer, v_stage, v_item_status, v_round, v_year_status);
    INSERT INTO privacy_access_log(reviewer_id, item_id) VALUES(v_reviewer, p_item);
    SELECT i.item_id, f.year_id, f.student_id, s.student_name, f.notes, p.project_name, p.rule_key,
           i.details, i.claimed_score, i.occurred_on, i.status, f.round_no, i.initial_score, i.final_score,
           i.paper_title, i.is_corresponding
    FROM application_item i JOIN application_form f USING (form_id)
    JOIN student s USING (student_id) JOIN assessment_project p USING (project_id)
    WHERE i.item_id = p_item;
    SELECT e.evidence_id, e.file_name, e.sha256, e.uploaded_at, e.active
    FROM evidence e
    WHERE e.item_id = p_item AND (e.active OR EXISTS (
        SELECT 1 FROM review_snapshot_evidence se
        JOIN review_record rr ON rr.review_id = se.review_id
        WHERE se.evidence_id = e.evidence_id AND rr.item_id = p_item
    )) ORDER BY e.evidence_id;
    SELECT review_id, reviewer_id, stage, round_no, revision, reviewed_at, decision, opinion, approved_score
    FROM review_record WHERE item_id = p_item ORDER BY review_id;
    SELECT n.note_id, n.reviewer_id, r.reviewer_name, n.note, n.created_at
    FROM supervision_note n JOIN reviewer r USING (reviewer_id)
    WHERE n.item_id = p_item ORDER BY n.note_id;
    COMMIT;
END$$

DROP PROCEDURE IF EXISTS review_queue$$
CREATE PROCEDURE review_queue(IN p_year VARCHAR(24), IN p_filter VARCHAR(16))
READS SQL DATA
BEGIN
    DECLARE v_role VARCHAR(16);
    DECLARE v_scope VARCHAR(24);
    IF p_filter IS NULL OR p_filter NOT IN ('pending','returned','completed','all') THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '筛选值为 pending、returned、completed 或 all';
    END IF;
    -- 先解析调用者审核人身份与班级范围，再以常量等值过滤（避免 OR + IS NULL 迫使全表扫描）。
    SELECT review_role, class_id INTO v_role, v_scope
    FROM reviewer WHERE login_name = SUBSTRING_INDEX(USER(), '@', 1);
    IF v_role IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '当前数据库账号未绑定审核人员';
    END IF;
    SELECT i.item_id, f.form_id, a.class_id, f.student_id, p.project_name,
           i.status, f.round_no, f.submitted_at, i.initial_score, i.final_score,
           (SELECT COUNT(*) FROM supervision_note n WHERE n.item_id = i.item_id) AS note_count
    FROM student_year_assessment a
    JOIN application_form f ON f.student_id = a.student_id AND f.year_id = a.year_id
    JOIN application_item i USING (form_id)
    JOIN assessment_project p USING (project_id)
    WHERE a.year_id = p_year
    AND (v_scope IS NULL OR a.class_id = v_scope)
    AND f.status <> 'void'
    AND i.status NOT IN ('draft','withdrawn')
    AND (p_filter = 'all' OR (p_filter = 'pending' AND i.status = CONCAT(v_role, '_pending'))
         OR (p_filter = 'returned' AND i.status = 'returned')
         OR (p_filter = 'completed' AND i.status = 'approved'))
    ORDER BY f.submitted_at, i.item_id;
END$$

DROP PROCEDURE IF EXISTS my_form_status$$
CREATE PROCEDURE my_form_status(IN p_year VARCHAR(24))
READS SQL DATA
BEGIN
    SELECT f.form_id, f.status, f.round_no, f.submitted_at, f.modified_at
    FROM student s JOIN application_form f USING (student_id)
    WHERE s.login_name = SUBSTRING_INDEX(USER(), '@', 1) AND f.year_id = p_year;
    SELECT i.item_id, i.project_id, i.status, i.initial_score, i.final_score, i.paper_title, i.is_corresponding,
           r.round_no AS returned_in_round, r.opinion AS return_reason
    FROM student s JOIN application_form f USING (student_id)
    JOIN application_item i USING (form_id)
    LEFT JOIN review_record r ON r.review_id = (
        SELECT MAX(rr.review_id) FROM review_record rr
        WHERE rr.item_id = i.item_id AND rr.decision = 'return'
    )
    WHERE s.login_name = SUBSTRING_INDEX(USER(), '@', 1) AND f.year_id = p_year
    ORDER BY i.item_id;
END$$

DROP PROCEDURE IF EXISTS admin_reinstate_item$$
CREATE PROCEDURE admin_reinstate_item(IN p_item BIGINT UNSIGNED, IN p_reason VARCHAR(255))
BEGIN
    DECLARE v_year VARCHAR(24);
    DECLARE v_status VARCHAR(24);
    DECLARE v_year_status VARCHAR(16);
    DECLARE v_opens, v_deadline DATETIME;
    DECLARE v_stage VARCHAR(16);
    DECLARE v_decision VARCHAR(12);
    DECLARE v_new_status VARCHAR(24);
    DECLARE v_admin INT DEFAULT 0;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
    -- v14 修正：CURRENT_ROLE() 在 DEFINER 过程内恒为 NONE，改用角色授予关系判断调用者；
    -- 定义者无系统表读取权限时回退拒绝（不误放行）。
    BEGIN
        DECLARE CONTINUE HANDLER FOR SQLEXCEPTION SET v_admin = 0;
        SELECT COUNT(*) INTO v_admin FROM mysql.role_edges
        WHERE TO_USER = SUBSTRING_INDEX(USER(), '@', 1)
          AND TO_HOST = SUBSTRING_INDEX(USER(), '@', -1)
          AND FROM_USER = 'sa_admin';
    END;
    IF v_admin = 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '仅管理员可恢复被驳回的条目';
    END IF;
    IF p_reason IS NULL OR CHAR_LENGTH(TRIM(p_reason)) = 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '请填写恢复原因';
    END IF;
    START TRANSACTION;
    SELECT f.year_id, i.status INTO v_year, v_status
    FROM application_item i JOIN application_form f USING (form_id)
    WHERE i.item_id = p_item FOR UPDATE;
    IF v_year IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '申报条目不存在';
    END IF;
    CALL lock_assessment_year(v_year, v_year_status, v_opens, v_deadline);
    IF v_year_status NOT IN ('open','review') THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '仅在申报截止后、公示前的学年可恢复条目';
    END IF;
    IF UTC_TIMESTAMP() < v_deadline THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '申报截止前请由学生自行撤回重提';
    END IF;
    IF v_status <> 'returned' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '只有被驳回的条目可恢复';
    END IF;
    SELECT stage, decision INTO v_stage, v_decision
    FROM review_record WHERE item_id = p_item ORDER BY review_id DESC LIMIT 1;
    IF v_decision IS NULL OR v_decision <> 'return' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '最后一条审核记录不是驳回，无法恢复';
    END IF;
    SET v_new_status = IF(v_stage = 'counselor', 'final_pending', CONCAT(v_stage, '_pending'));
    UPDATE application_item SET status = v_new_status WHERE item_id = p_item;
    INSERT INTO admin_operation_log(operator_login, action, target_id, detail)
    VALUES (SUBSTRING_INDEX(USER(), '@', 1), 'reinstate_item', v_year,
            CONCAT('item=', p_item, ', stage=', v_stage, ', reason=', p_reason));
    COMMIT;
    SELECT p_item AS item_id, v_new_status AS new_status;
END$$

DROP PROCEDURE IF EXISTS web_supervision_note$$
CREATE PROCEDURE web_supervision_note(IN p_item BIGINT UNSIGNED, IN p_note TEXT)
BEGIN
    DECLARE v_reviewer, v_round INT UNSIGNED;
    DECLARE v_stage, v_year_status VARCHAR(16);
    DECLARE v_item_status VARCHAR(24);
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        IF @sa_denial_reason IS NOT NULL THEN
            INSERT INTO access_denied_log(login_name, item_id, evidence_id, reason)
            VALUES (SUBSTRING_INDEX(USER(), '@', 1), @sa_denial_item, @sa_denial_evidence, @sa_denial_reason);
            SET @sa_denial_item = NULL, @sa_denial_evidence = NULL, @sa_denial_reason = NULL;
        END IF;
        RESIGNAL;
    END;
    START TRANSACTION;
    CALL lock_review_item(p_item, v_reviewer, v_stage, v_item_status, v_round, v_year_status);
    IF v_stage <> 'counselor' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '仅辅导员可提监督异议';
    END IF;
    IF v_item_status = 'withdrawn' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '已撤销条目不可提异议';
    END IF;
    IF p_note IS NULL OR CHAR_LENGTH(TRIM(p_note)) = 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '请填写异议内容';
    END IF;
    INSERT INTO supervision_note(item_id, reviewer_id, note) VALUES (p_item, v_reviewer, TRIM(p_note));
    COMMIT;
END$$

DELIMITER ;

GRANT EXECUTE ON PROCEDURE student_assessment.reopen_form TO 'sa_student';

GRANT EXECUTE ON PROCEDURE student_assessment.submit_form TO 'sa_student';

GRANT EXECUTE ON PROCEDURE student_assessment.review_item TO 'sa_reviewer';

GRANT EXECUTE ON PROCEDURE student_assessment.read_review_item TO 'sa_reviewer', 'sa_student';

GRANT EXECUTE ON PROCEDURE student_assessment.review_queue TO 'sa_reviewer';

GRANT EXECUTE ON PROCEDURE student_assessment.my_form_status TO 'sa_student';

GRANT EXECUTE ON PROCEDURE student_assessment.admin_reinstate_item TO 'sa_admin';

GRANT EXECUTE ON PROCEDURE student_assessment.web_supervision_note TO 'sa_reviewer';
