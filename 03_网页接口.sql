-- 给现有学生综测库安装网页所需的最小权限接口。
USE student_assessment;
-- v15 R3：隔离级别统一在会话层设置一次（存储过程内不再设置）。
-- 网页后端在每次建连后自动执行同样语句；SQL 客户端用户在本会话开头执行一次即可。
SET SESSION TRANSACTION ISOLATION LEVEL READ COMMITTED;

CREATE OR REPLACE VIEW web_years AS
SELECT year_id, year_name, starts_on, ends_on, opens_at, deadline_at, status, published_at
FROM academic_year WHERE status <> 'draft';

DELIMITER $$
CREATE PROCEDURE web_profile()
READS SQL DATA
BEGIN
    SELECT student_id AS person_id, student_name AS name, 'student' AS actor, class_id
    FROM student WHERE login_name = SUBSTRING_INDEX(USER(), '@', 1)
    UNION ALL
    SELECT CAST(reviewer_id AS CHAR), reviewer_name, review_role, class_id
    FROM reviewer WHERE login_name = SUBSTRING_INDEX(USER(), '@', 1);
END$$

-- 提交后的私密资料沿用原有访问约束。作者在本人草稿中可回读编辑字段和附件名称。
CREATE PROCEDURE web_draft(IN p_year VARCHAR(24))
READS SQL DATA
BEGIN
    SELECT f.notes
    FROM application_form f JOIN student s USING (student_id)
    WHERE s.login_name = SUBSTRING_INDEX(USER(), '@', 1) AND f.year_id = p_year AND f.status = 'draft';
    SELECT i.item_id, i.project_id, i.details, i.claimed_score, i.occurred_on, i.paper_title, i.is_corresponding
    FROM application_form f JOIN student s USING (student_id) JOIN application_item i USING (form_id)
    WHERE s.login_name = SUBSTRING_INDEX(USER(), '@', 1) AND f.year_id = p_year
      AND f.status = 'draft' AND i.status = 'draft'
    ORDER BY i.item_id;
    SELECT e.evidence_id, e.item_id, e.file_name
    FROM application_form f JOIN student s USING (student_id) JOIN application_item i USING (form_id)
    JOIN evidence e USING (item_id)
    WHERE s.login_name = SUBSTRING_INDEX(USER(), '@', 1) AND f.year_id = p_year
      AND f.status = 'draft' AND i.status = 'draft' AND e.active
    ORDER BY e.evidence_id;
END$$

CREATE PROCEDURE web_close_submissions(IN p_year VARCHAR(24))
BEGIN
    DECLARE v_status VARCHAR(16);
    DECLARE v_opens, v_deadline DATETIME;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
    START TRANSACTION;
    CALL lock_assessment_year(p_year, v_status, v_opens, v_deadline);
    IF v_status <> 'open' OR UTC_TIMESTAMP() <= v_opens THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '只有已经开放的学年可结束申报';
    END IF;
    UPDATE academic_year SET status = 'review', deadline_at = LEAST(deadline_at, UTC_TIMESTAMP())
    WHERE year_id = p_year;
    COMMIT;
END$$

-- v14（G11）：事件调度器被关闭时的手工兜底。与事件 open_due_years 同口径，
-- 只开放"已到 opens_at"的草稿学年，不提供提前开放能力（避免绕过时间锁）。
CREATE PROCEDURE web_open_submissions(IN p_year VARCHAR(24))
BEGIN
    DECLARE v_status VARCHAR(16);
    DECLARE v_opens, v_deadline DATETIME;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
    START TRANSACTION;
    CALL lock_assessment_year(p_year, v_status, v_opens, v_deadline);
    IF v_status <> 'draft' OR UTC_TIMESTAMP() < v_opens THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '只有已到开放时刻的草稿学年可手工开放';
    END IF;
    UPDATE academic_year SET status = 'open' WHERE year_id = p_year;
    COMMIT;
END$$
-- v19：辅导员环外监督异议。只标记不审批，不阻断流程。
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

GRANT SELECT ON student_assessment.web_years TO 'sa_student', 'sa_reviewer', 'sa_analyst', 'sa_publisher';
GRANT SELECT ON student_assessment.project_submission_statistics TO 'sa_publisher';
GRANT EXECUTE ON PROCEDURE student_assessment.web_profile TO 'sa_student', 'sa_reviewer';
GRANT EXECUTE ON PROCEDURE student_assessment.web_draft TO 'sa_student';
GRANT EXECUTE ON PROCEDURE student_assessment.web_close_submissions TO 'sa_publisher';
GRANT EXECUTE ON PROCEDURE student_assessment.web_open_submissions TO 'sa_publisher', 'sa_admin';
GRANT EXECUTE ON PROCEDURE student_assessment.web_supervision_note TO 'sa_reviewer';

