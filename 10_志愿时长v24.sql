-- v24：志愿服务单独约束。
-- 学生填志愿北京总时长并上传证明截图；初审/终审只核对时长与截图是否一致，通过不给分；
-- 公示时按年级对已通过志愿时长排名，按细则档（前10%含=1、10%-20%含=0.8、20%-30%含=0.5、30%以后=0）
-- 折算档分计入 C 组件与总分。排名百分比=名次/同年级参与人数，同名次并列（RANK）。
USE student_assessment;
DELIMITER $$

-- 1) 条目增加志愿时长列（仅志愿项目使用，触发器强制）。
DROP PROCEDURE IF EXISTS sa_migrate_v24$$
CREATE PROCEDURE sa_migrate_v24()
BEGIN
    IF NOT EXISTS (SELECT 1 FROM information_schema.COLUMNS
                   WHERE TABLE_SCHEMA = 'student_assessment' AND TABLE_NAME = 'application_item'
                     AND COLUMN_NAME = 'volunteer_hours') THEN
        ALTER TABLE application_item
            ADD COLUMN volunteer_hours DECIMAL(6,1) NULL COMMENT '志愿北京本学年总时长（小时，仅志愿项目）' AFTER is_corresponding,
            ADD CHECK (volunteer_hours IS NULL OR volunteer_hours >= 0);
    END IF;
END$$
CALL sa_migrate_v24()$$
DROP PROCEDURE sa_migrate_v24$$

CREATE TABLE IF NOT EXISTS volunteer_band (
    year_id VARCHAR(24) NOT NULL,
    student_id VARCHAR(24) NOT NULL,
    hours DECIMAL(7,1) NOT NULL COMMENT '已通过志愿条目时长合计',
    rank_no INT UNSIGNED NOT NULL COMMENT '同年级时长名次（并列同名次）',
    participant_count INT UNSIGNED NOT NULL COMMENT '同年级参与排名人数',
    band_score DECIMAL(4,2) NOT NULL COMMENT '按细则档折算加分，计入 C',
    PRIMARY KEY (year_id, student_id),
    FOREIGN KEY (year_id) REFERENCES academic_year(year_id),
    FOREIGN KEY (student_id) REFERENCES student(student_id)
) COMMENT='公示时志愿时长排名折算档分（v24）'$$
GRANT SELECT ON student_assessment.volunteer_band TO 'sa_student', 'sa_reviewer'$$

-- 志愿通过允许不给分：表级 CHECK 无法引用项目表，放宽为"给分只出现在初审/终审通过且非负"；
-- 非志愿项目通过必须给分仍由 review_item 过程强制。
DROP PROCEDURE IF EXISTS sa_migrate_v24_check$$
CREATE PROCEDURE sa_migrate_v24_check()
BEGIN
    IF EXISTS (SELECT 1 FROM information_schema.TABLE_CONSTRAINTS
               WHERE CONSTRAINT_SCHEMA = 'student_assessment' AND TABLE_NAME = 'review_record'
                 AND CONSTRAINT_NAME = 'chk_review_score') THEN
        ALTER TABLE review_record DROP CHECK chk_review_score;
    END IF;
    ALTER TABLE review_record ADD CONSTRAINT chk_review_score CHECK (round_no > 0 AND
        (approved_score IS NULL OR approved_score >= 0) AND
        (approved_score IS NULL OR (stage IN ('initial','final') AND decision = 'pass')));
END$$
CALL sa_migrate_v24_check()$$
DROP PROCEDURE sa_migrate_v24_check$$

-- 2) 条目触发器：志愿项目必填时长，非志愿项目不得带时长。
DROP TRIGGER IF EXISTS check_item_project_rule_ins$$
CREATE TRIGGER check_item_project_rule_ins BEFORE INSERT ON application_item FOR EACH ROW
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM application_form f
        JOIN student_year_assessment a ON a.student_id = f.student_id AND a.year_id = f.year_id
        JOIN assessment_project p ON p.project_id = NEW.project_id
        WHERE f.form_id = NEW.form_id AND p.rule_id = a.rule_id
    ) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '项目不属于该学生本年度的规则';
    END IF;
    IF NEW.claimed_score > (SELECT score_cap FROM assessment_project
                            WHERE project_id = NEW.project_id) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '申报分不能超过单项封顶分';
    END IF;
    IF (SELECT rule_key FROM assessment_project WHERE project_id = NEW.project_id) = 'paper' THEN
        IF NEW.paper_title IS NULL OR CHAR_LENGTH(TRIM(NEW.paper_title)) = 0 OR NEW.is_corresponding IS NULL THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '论文项目须填写论文题目并选择是否通讯作者';
        END IF;
        SET NEW.paper_title = TRIM(NEW.paper_title);
    ELSEIF NEW.paper_title IS NOT NULL OR NEW.is_corresponding IS NOT NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '非论文项目不接受论文题目/通讯作者字段';
    END IF;
    IF (SELECT rule_key FROM assessment_project WHERE project_id = NEW.project_id) = 'volunteer' THEN
        IF NEW.volunteer_hours IS NULL THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '志愿项目须填写志愿时长';
        END IF;
    ELSEIF NEW.volunteer_hours IS NOT NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '非志愿项目不接受志愿时长字段';
    END IF;
    IF NEW.status <> 'withdrawn' AND EXISTS (
        SELECT 1 FROM assessment_project p
        WHERE p.project_id = NEW.project_id AND p.max_items IS NOT NULL
          AND (SELECT COUNT(*) FROM application_item i
               WHERE i.form_id = NEW.form_id AND i.project_id = NEW.project_id
                 AND i.status <> 'withdrawn') >= p.max_items
    ) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '该项目本年度申报条数已达上限';
    END IF;
END$$

DROP TRIGGER IF EXISTS check_item_project_rule_upd$$
CREATE TRIGGER check_item_project_rule_upd BEFORE UPDATE ON application_item FOR EACH ROW
BEGIN
    IF (NEW.form_id <> OLD.form_id OR NEW.project_id <> OLD.project_id) AND NOT EXISTS (
        SELECT 1 FROM application_form f
        JOIN student_year_assessment a ON a.student_id = f.student_id AND a.year_id = f.year_id
        JOIN assessment_project p ON p.project_id = NEW.project_id
        WHERE f.form_id = NEW.form_id AND p.rule_id = a.rule_id
    ) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '项目不属于该学生本年度的规则';
    END IF;
    IF NEW.claimed_score > (SELECT score_cap FROM assessment_project
                            WHERE project_id = NEW.project_id) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '申报分不能超过单项封顶分';
    END IF;
    IF (SELECT rule_key FROM assessment_project WHERE project_id = NEW.project_id) = 'paper' THEN
        IF NEW.paper_title IS NULL OR CHAR_LENGTH(TRIM(NEW.paper_title)) = 0 OR NEW.is_corresponding IS NULL THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '论文项目须填写论文题目并选择是否通讯作者';
        END IF;
        SET NEW.paper_title = TRIM(NEW.paper_title);
    ELSEIF NEW.paper_title IS NOT NULL OR NEW.is_corresponding IS NOT NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '非论文项目不接受论文题目/通讯作者字段';
    END IF;
    IF (SELECT rule_key FROM assessment_project WHERE project_id = NEW.project_id) = 'volunteer' THEN
        IF NEW.volunteer_hours IS NULL THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '志愿项目须填写志愿时长';
        END IF;
    ELSEIF NEW.volunteer_hours IS NOT NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '非志愿项目不接受志愿时长字段';
    END IF;
    IF NEW.status <> 'withdrawn' AND EXISTS (
        SELECT 1 FROM assessment_project p
        WHERE p.project_id = NEW.project_id AND p.max_items IS NOT NULL
          AND (SELECT COUNT(*) FROM application_item i
               WHERE i.form_id = NEW.form_id AND i.project_id = NEW.project_id
                 AND i.item_id <> NEW.item_id AND i.status <> 'withdrawn') >= p.max_items
    ) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '该项目本年度申报条数已达上限';
    END IF;
END$$

-- 3) 保存条目：志愿项目收时长、申报分记 0（加分由公示排名产生）。
DROP PROCEDURE IF EXISTS save_item$$
CREATE PROCEDURE save_item(
    IN p_year VARCHAR(24), IN p_item BIGINT UNSIGNED, IN p_project INT UNSIGNED,
    IN p_details TEXT, IN p_claim DECIMAL(10,2), IN p_date DATE,
    IN p_paper_title VARCHAR(255), IN p_is_corresponding BOOLEAN,
    IN p_hours DECIMAL(6,1)
)
BEGIN
    DECLARE v_student VARCHAR(24);
    DECLARE v_rule INT UNSIGNED;
    DECLARE v_form, v_item BIGINT UNSIGNED;
    DECLARE v_status VARCHAR(16);
    DECLARE v_rule_key VARCHAR(32);
    DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
    START TRANSACTION;
    CALL lock_student_form(p_year, v_student, v_rule, v_form, v_status);
    IF v_form IS NULL OR v_status <> 'draft' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '请先建立或撤回本学年的草稿表单';
    END IF;
    IF p_details IS NULL OR CHAR_LENGTH(TRIM(p_details)) = 0 OR p_claim IS NULL OR p_claim < 0
       OR p_date IS NULL OR NOT EXISTS (
           SELECT 1 FROM academic_year WHERE year_id = p_year AND p_date BETWEEN starts_on AND ends_on
       ) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '细节、申报分值或发生日期无效';
    END IF;
    SELECT rule_key INTO v_rule_key FROM assessment_project
    WHERE project_id = p_project AND rule_id = v_rule;
    IF v_rule_key IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '项目不属于本学年规则';
    END IF;
    IF v_rule_key = 'paper' THEN
        IF p_paper_title IS NULL OR CHAR_LENGTH(TRIM(p_paper_title)) = 0
           OR p_is_corresponding IS NULL THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '论文项目须填写论文题目并选择是否通讯作者';
        END IF;
        SET p_paper_title = TRIM(p_paper_title);
    ELSE
        IF p_paper_title IS NOT NULL OR p_is_corresponding IS NOT NULL THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '非论文项目不接受论文题目/通讯作者字段';
        END IF;
    END IF;
    IF v_rule_key = 'volunteer' THEN
        IF p_hours IS NULL OR p_hours < 0 THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '志愿项目须填写非负志愿时长';
        END IF;
        SET p_claim = 0;
    ELSEIF p_hours IS NOT NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '非志愿项目不接受志愿时长字段';
    END IF;
    IF p_item IS NULL THEN
        INSERT INTO application_item(form_id, project_id, details, claimed_score, occurred_on,
                                     paper_title, is_corresponding, volunteer_hours)
        VALUES(v_form, p_project, p_details, p_claim, p_date, p_paper_title, p_is_corresponding, p_hours);
        SET v_item = LAST_INSERT_ID();
    ELSE
        IF NOT EXISTS (SELECT 1 FROM application_item
                       WHERE item_id = p_item AND form_id = v_form AND status = 'draft') THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '条目不在本人当前草稿内';
        END IF;
        UPDATE application_item
        SET project_id = p_project, details = p_details, claimed_score = p_claim, occurred_on = p_date,
            paper_title = p_paper_title, is_corresponding = p_is_corresponding, volunteer_hours = p_hours
        WHERE item_id = p_item;
        SET v_item = p_item;
    END IF;
    UPDATE application_form SET modified_at = UTC_TIMESTAMP(6) WHERE form_id = v_form;
    COMMIT;
    SELECT v_item AS item_id;
END$$
GRANT EXECUTE ON PROCEDURE student_assessment.save_item TO 'sa_student'$$

-- 4) 审核：志愿项目只核对时长与证明，通过/驳回均不带分。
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
    DECLARE v_rule_key VARCHAR(32);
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
    SELECT p.rule_key INTO v_rule_key
    FROM application_item i JOIN assessment_project p USING (project_id)
    WHERE i.item_id = p_item;
    IF v_rule_key = 'volunteer' AND p_final_score IS NOT NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '志愿项目只核对时长与证明，不填写分数';
    END IF;
    SELECT claimed_score INTO v_claim FROM application_item WHERE item_id = p_item;
    SELECT p.score_cap, p.total_cap INTO v_item_cap, v_total_cap
    FROM application_item i JOIN assessment_project p USING (project_id)
    WHERE i.item_id = p_item;
    IF v_rule_key <> 'volunteer' THEN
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
    END IF;
    IF v_stage = 'final' AND p_decision = 'pass' THEN
        SELECT MIN(item_id) INTO v_locked FROM application_item
        WHERE form_id = (SELECT form_id FROM application_item WHERE item_id = p_item)
        FOR UPDATE;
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
GRANT EXECUTE ON PROCEDURE student_assessment.review_item TO 'sa_reviewer'$$

-- 5) 回读过程补时长列。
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
           i.paper_title, i.is_corresponding, i.volunteer_hours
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
GRANT EXECUTE ON PROCEDURE student_assessment.read_review_item TO 'sa_reviewer', 'sa_student'$$

DROP PROCEDURE IF EXISTS my_form_status$$
CREATE PROCEDURE my_form_status(IN p_year VARCHAR(24))
READS SQL DATA
BEGIN
    SELECT f.form_id, f.status, f.round_no, f.submitted_at, f.modified_at
    FROM student s JOIN application_form f USING (student_id)
    WHERE s.login_name = SUBSTRING_INDEX(USER(), '@', 1) AND f.year_id = p_year;
    SELECT i.item_id, i.project_id, i.status, i.initial_score, i.final_score, i.paper_title, i.is_corresponding,
           i.volunteer_hours,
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
GRANT EXECUTE ON PROCEDURE student_assessment.my_form_status TO 'sa_student'$$

DROP PROCEDURE IF EXISTS web_draft$$
CREATE PROCEDURE web_draft(IN p_year VARCHAR(24))
READS SQL DATA
BEGIN
    SELECT f.notes
    FROM application_form f JOIN student s USING (student_id)
    WHERE s.login_name = SUBSTRING_INDEX(USER(), '@', 1) AND f.year_id = p_year AND f.status = 'draft';
    SELECT i.item_id, i.project_id, i.details, i.claimed_score, i.occurred_on, i.paper_title, i.is_corresponding,
           i.volunteer_hours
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
GRANT EXECUTE ON PROCEDURE student_assessment.web_draft TO 'sa_student'$$

-- 6) 公示：先按年级折算志愿档分，再计入 C 与总分；校验码覆盖折算后的组件分。
DROP PROCEDURE IF EXISTS publish_year$$
CREATE PROCEDURE publish_year(IN p_year VARCHAR(24))
BEGIN
    DECLARE v_status VARCHAR(16);
    DECLARE v_opens, v_deadline DATETIME;
    DECLARE v_batch DATETIME(6);
    DECLARE v_checksum CHAR(64);
    DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
    START TRANSACTION;
    CALL lock_assessment_year(p_year, v_status, v_opens, v_deadline);
    IF v_status NOT IN ('open','review') OR UTC_TIMESTAMP() < v_deadline THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '仅在申报截止后且学年尚未公示时发布';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM student_year_assessment WHERE year_id = p_year) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '没有可发布的测评档案';
    END IF;
    IF EXISTS (
        SELECT 1 FROM student s
        WHERE NOT EXISTS (SELECT 1 FROM student_year_assessment a
                          WHERE a.student_id = s.student_id AND a.year_id = p_year)
          AND NOT EXISTS (SELECT 1 FROM assessment_exemption e
                          WHERE e.student_id = s.student_id AND e.year_id = p_year)
    ) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '存在未建档且未登记豁免的学生，公示名单将不完整';
    END IF;
    IF EXISTS (
        SELECT 1 FROM student_year_assessment a JOIN student s ON s.student_id = a.student_id
        WHERE a.year_id = p_year
        GROUP BY s.grade_year
        HAVING COUNT(DISTINCT a.rule_id) > 1
    ) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '同一年级存在多个规则版本，请统一档案规则后再公示';
    END IF;
    IF EXISTS (
        SELECT 1 FROM application_form f JOIN application_item i USING (form_id)
        WHERE f.year_id = p_year AND f.status = 'submitted'
        AND i.status NOT IN ('approved','withdrawn')
    ) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '存在尚未通过终审的已提交表单';
    END IF;
    IF EXISTS (SELECT 1 FROM calculation_input
               WHERE year_id = p_year AND (a_score IS NULL OR b1_input IS NULL)) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '存在尚未录入 A/B1 基础分的测评档案（未提交者请先录入或作废）';
    END IF;
    IF EXISTS (
        SELECT 1 FROM calculation_input c JOIN assessment_rule ar ON ar.rule_id = c.rule_id
        WHERE c.year_id = p_year AND (c.a_score > ar.a_cap OR c.b1_score > ar.b1_cap)
    ) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'A/B1 超过规则满分，请检查基础分或绩点/加权平均分';
    END IF;
    -- v24：志愿时长排名折算。参与人=本学年有已通过志愿条目的学生；
    -- 百分比=名次/同年级参与人数（RANK 并列同名次），含边界：<=10% / <=20% / <=30%。
    DELETE FROM volunteer_band WHERE year_id = p_year;
    INSERT INTO volunteer_band(year_id, student_id, hours, rank_no, participant_count, band_score)
    SELECT p_year, t.student_id, t.hours, t.rnk, t.n,
           CASE WHEN t.rnk / t.n <= 0.10 THEN 1
                WHEN t.rnk / t.n <= 0.20 THEN 0.8
                WHEN t.rnk / t.n <= 0.30 THEN 0.5
                ELSE 0 END
    FROM (
        SELECT x.student_id, x.hours,
               CAST(RANK() OVER (PARTITION BY s.grade_year ORDER BY x.hours DESC) AS UNSIGNED) AS rnk,
               COUNT(*) OVER (PARTITION BY s.grade_year) AS n
        FROM (
            SELECT f.student_id, SUM(i.volunteer_hours) AS hours
            FROM application_form f JOIN application_item i USING (form_id)
            JOIN assessment_project p USING (project_id)
            WHERE f.year_id = p_year AND f.status IN ('submitted','completed')
              AND i.status = 'approved' AND p.rule_key = 'volunteer'
            GROUP BY f.student_id
        ) x JOIN student s USING (student_id)
    ) t;
    SET v_batch = UTC_TIMESTAMP(6);
    INSERT INTO assessment_result(student_id, year_id, total_score)
    SELECT c.student_id, c.year_id,
           ROUND(COALESCE(c.a_score, 0) + COALESCE(c.b1_score, 0) + c.b2_score + c.c_score
                 + COALESCE(v.band_score, 0), 2)
    FROM calculation_input c
    LEFT JOIN volunteer_band v ON v.student_id = c.student_id AND v.year_id = c.year_id
    WHERE c.year_id = p_year;
    INSERT INTO component_score(result_id, component, score)
    SELECT r.result_id, 'A', c.a_score
    FROM assessment_result r JOIN calculation_input c USING (student_id, year_id)
    WHERE c.year_id = p_year
    UNION ALL
    SELECT r.result_id, 'B1', c.b1_score
    FROM assessment_result r JOIN calculation_input c USING (student_id, year_id)
    WHERE c.year_id = p_year
    UNION ALL
    SELECT r.result_id, 'B2', c.b2_score
    FROM assessment_result r JOIN calculation_input c USING (student_id, year_id)
    WHERE c.year_id = p_year
    UNION ALL
    SELECT r.result_id, 'C', c.c_score + COALESCE(v.band_score, 0)
    FROM assessment_result r JOIN calculation_input c USING (student_id, year_id)
    LEFT JOIN volunteer_band v ON v.student_id = c.student_id AND v.year_id = c.year_id
    WHERE c.year_id = p_year;
    INSERT INTO assessment_ranking(year_id, student_id, rank_no)
    SELECT r.year_id, r.student_id,
           CAST(DENSE_RANK() OVER (PARTITION BY r.year_id, s.grade_year
                                   ORDER BY r.total_score DESC) AS UNSIGNED)
    FROM assessment_result r JOIN student s USING (student_id)
    WHERE r.year_id = p_year;
    CALL calc_publication_digest(p_year, v_batch, v_checksum);
    INSERT INTO publication_batch(year_id, checksum) VALUES (p_year, v_checksum);
    UPDATE application_form SET status = 'completed' WHERE year_id = p_year AND status = 'submitted';
    UPDATE application_form SET status = 'void', modified_at = UTC_TIMESTAMP(6)
    WHERE year_id = p_year AND status = 'draft';
    UPDATE academic_year SET status = 'published', published_at = v_batch WHERE year_id = p_year;
    INSERT INTO admin_operation_log(operator_login, action, target_id, detail)
    VALUES (SUBSTRING_INDEX(USER(), '@', 1), 'publish_year', p_year, CONCAT('batch=', v_batch));
    COMMIT;
END$$
GRANT EXECUTE ON PROCEDURE student_assessment.publish_year TO 'sa_publisher', 'sa_admin'$$
DELIMITER ;