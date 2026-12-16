-- v23：恢复申报（院系终审操作）。审核中/已公示的学年可退回开放申报：
-- 作废本次公示结果与校验码、表单退回 submitted/draft、截止顺延；审完重新结束申报并公示。
-- 幂等：重建过程后补授 EXECUTE。过程以 DEFINER 权限运行，故可清理无直接写权限的 publication_batch。
USE student_assessment;
DROP PROCEDURE IF EXISTS web_reopen_submissions;
DELIMITER $$
CREATE PROCEDURE web_reopen_submissions(IN p_year VARCHAR(24), IN p_days INT)
BEGIN
    DECLARE v_status VARCHAR(16);
    DECLARE v_opens, v_deadline DATETIME;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
    START TRANSACTION;
    CALL lock_assessment_year(p_year, v_status, v_opens, v_deadline);
    IF v_status NOT IN ('review','published') THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '只有审核中或已公示的学年可恢复申报';
    END IF;
    IF p_days IS NULL OR p_days < 1 OR p_days > 365 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '顺延天数须在 1 到 365 之间';
    END IF;
    DELETE c FROM component_score c JOIN assessment_result r USING (result_id) WHERE r.year_id = p_year;
    DELETE FROM assessment_ranking WHERE year_id = p_year;
    DELETE FROM assessment_result WHERE year_id = p_year;
    DELETE FROM publication_batch WHERE year_id = p_year;
    UPDATE application_form SET status = 'submitted', modified_at = UTC_TIMESTAMP(6)
     WHERE year_id = p_year AND status = 'completed';
    UPDATE application_form SET status = 'draft', modified_at = UTC_TIMESTAMP(6)
     WHERE year_id = p_year AND status = 'void';
    UPDATE academic_year SET status = 'open', published_at = NULL,
           deadline_at = UTC_TIMESTAMP() + INTERVAL p_days DAY
     WHERE year_id = p_year;
    INSERT INTO admin_operation_log(operator_login, action, target_id, detail)
    VALUES (SUBSTRING_INDEX(USER(), '@', 1), 'reopen_submissions', p_year, CONCAT('days=', p_days));
    COMMIT;
END$$
DELIMITER ;
GRANT EXECUTE ON PROCEDURE student_assessment.web_reopen_submissions TO 'sa_reviewer';

-- v23：给"已公示不能退回"守卫开一个受审计的例外——恢复申报过程先作废公示批次
-- （删 publication_batch）再退状态；批次校验码仍在时任何退回依旧被触发器阻断。
DROP TRIGGER IF EXISTS keep_year_rule;
DELIMITER $$
CREATE TRIGGER keep_year_rule BEFORE UPDATE ON academic_year FOR EACH ROW
BEGIN
    IF OLD.status <> 'draft' AND (NEW.starts_on <> OLD.starts_on OR NEW.ends_on <> OLD.ends_on
                                  OR NEW.opens_at <> OLD.opens_at) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '学年启用后不可修改起止日期与开放时刻';
    END IF;
    IF NEW.status = OLD.status AND OLD.status IN ('open','review','published')
       AND NEW.deadline_at < OLD.deadline_at THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '截止时间只能向后延';
    END IF;
    IF OLD.status = 'published' AND NEW.status <> 'published'
       AND EXISTS (SELECT 1 FROM publication_batch WHERE year_id = OLD.year_id) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '已公示学年不能退回';
    END IF;
    IF OLD.status <> 'draft' AND NEW.status = 'draft' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '已启用学年不能退回草稿';
    END IF;
    IF NEW.status = 'published' AND OLD.status <> 'published'
       AND NOT EXISTS (SELECT 1 FROM publication_batch WHERE year_id = NEW.year_id) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '学年公示须经发布流程生成结果与校验码';
    END IF;
END$$
DELIMITER ;