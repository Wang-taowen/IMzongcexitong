"""真实口径下的约束负例与审计闭环测试。

覆盖：单项封顶/条数上限、学年时间锁与防重叠、规则匹配、A/B1 公式、
学生自查、公示与年级 20% 配额、越权留痕、驳回重提 diff、作废兜底、
事件调度器、管理员审计、公示校验码、材料查重、规则版本链、状态变更日志；
v11 增：AI 草稿读/写越权负例（web_ai_draft / web_save_ai_draft 范围门）、
学生读取材料正文被拒（read_evidence 经 lock_review_item 拦截，即便已授 EXECUTE）；
v14 增：基础分变更留痕与档案班级快照范围、B1 原始值上限、管理员更正核定分、
截止后恢复被驳回条目（review_record.revision）、公示完整性/同年级单规则守卫、
豁免登记与撤销、基础分录入页返回 A/B1 填写上限、公示时草稿表单统一作废（G10）、
手工开放已到时刻的草稿学年（web_open_submissions）。
"""
import contextlib
import json
import os
from pathlib import Path
import tempfile
import unittest

from mysql import connector

from demo import demo_database

YEAR = "2026-2027"
HISTORY = "2025-2026"


class ConstraintAuditTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory(prefix="sa-constraints-", dir=os.getenv("SA_TEST_DIR"))
        cls.stack = contextlib.ExitStack()
        cls.config = cls.stack.enter_context(demo_database(cls.tmp.name))
        state = json.loads((Path(cls.tmp.name) / "local-state.json").read_text(encoding="utf-8"))

        def connect(user, password):
            return connector.connect(host=cls.config["MYSQL_HOST"], port=cls.config["MYSQL_PORT"],
                                     user=user, password=password, database="student_assessment",
                                     autocommit=True, connection_timeout=5)

        try:
            cls.root = connect("root", state["root_password"])
            cls.admin = connect("sa_demo_admin", state["passwords"]["admin"])
            cls.student = connect("sa_demo_s001", state["passwords"]["student"])
            cls.student_other = connect("sa_demo_s002", state["passwords"]["student_other"])
            cls.initial = connect("sa_demo_initial1", state["passwords"]["initial"])
            cls.initial_other = connect("sa_demo_initial2", state["passwords"]["initial_other"])
            cls.counselor = connect("sa_demo_counselor", state["passwords"]["counselor"])
            cls.final = connect("sa_demo_final", state["passwords"]["final"])
            cls.analyst = connect("sa_demo_analyst", state["passwords"]["analyst"])
            cls.publisher = connect("sa_demo_publisher", state["passwords"]["publisher"])
        except BaseException:
            cls.stack.close()
            cls.tmp.cleanup()
            raise

    @classmethod
    def tearDownClass(cls):
        for name in ("root", "admin", "student", "student_other", "initial",
                     "initial_other", "counselor", "final", "analyst", "publisher"):
            getattr(cls, name).close()
        cls.stack.close()
        cls.tmp.cleanup()

    def call(self, conn, name, *args):
        with conn.cursor() as cur:
            cur.callproc(name, args)
            return [([d[0] for d in rs.description], rs.fetchall()) for rs in cur.stored_results()]

    def query(self, conn, sql, args=None):
        with conn.cursor() as cur:
            cur.execute(sql, args or ())
            return cur.fetchall()

    # 以下按编号顺序执行：01 建草稿，02 提交并终审，08/12 依赖其结果。

    def test_01_item_cap(self):
        self.call(self.student, "save_form", YEAR, "约束测试：甲的表单")
        with self.assertRaises(connector.Error) as ctx:
            self.call(self.student, "save_item", YEAR, None, 101, "超过单项上限的论文", 7, "2026-10-10", "超限论文", False, None)
        self.assertIn("申报分不能超过单项封顶分", str(ctx.exception))

    def test_02_item_cap_and_max_items(self):
        self.call(self.student, "save_form", YEAR, "约束测试：条数与核定分")
        i1 = self.call(self.student, "save_item", YEAR, None, 104, "竞赛甲", 3.5, "2026-10-10", None, None, None)[0][1][0][0]
        i2 = self.call(self.student, "save_item", YEAR, None, 104, "竞赛乙", 3, "2026-10-11", None, None, None)[0][1][0][0]
        self.call(self.student, "add_evidence", YEAR, i1, "竞赛甲.txt", b"proof-a")
        self.call(self.student, "add_evidence", YEAR, i2, "竞赛乙.txt", b"proof-b")
        with self.assertRaises(connector.Error) as ctx:
            self.call(self.student, "save_item", YEAR, None, 104, "竞赛丙", 2, "2026-10-12", None, None, None)
        self.assertIn("申报条数已达上限", str(ctx.exception))
        self.call(self.student, "submit_form", YEAR)
        for item, score in ((i1, 3.5), (i2, 3)):
            self.call(self.initial, "review_item", item, "pass", None, score)
        with self.assertRaises(connector.Error) as ctx:
            self.call(self.counselor, "review_item", i1, "pass", None, 3.5)
        self.assertIn("辅导员为监督角色，不参与审批", str(ctx.exception))
        with self.assertRaises(connector.Error) as ctx:
            self.call(self.final, "review_item", i1, "pass", None, 4)
        self.assertIn("通过时须给分，且介于零与申报分之间", str(ctx.exception))
        self.call(self.final, "review_item", i1, "pass", None, 3.5)
        self.call(self.final, "review_item", i2, "pass", None, 3)
        rows = self.query(self.root, "SELECT final_score FROM application_item WHERE item_id IN (%s, %s)", (i1, i2))
        self.assertEqual(sorted(r[0] for r in rows), [3, 3.5])

    def test_03_year_time_lock(self):
        with self.assertRaises(connector.Error) as ctx:
            self.query(self.root, "UPDATE academic_year SET opens_at = opens_at + INTERVAL 1 HOUR WHERE year_id = %s", (YEAR,))
        self.assertIn("学年启用后不可修改起止日期与开放时刻", str(ctx.exception))

    def test_04_deadline_only_extends(self):
        with self.assertRaises(connector.Error) as ctx:
            self.query(self.root, "UPDATE academic_year SET deadline_at = deadline_at - INTERVAL 1 DAY WHERE year_id = %s", (YEAR,))
        self.assertIn("截止时间只能向后延", str(ctx.exception))

    def test_05_year_overlap(self):
        with self.assertRaises(connector.Error) as ctx:
            self.query(self.root,
                       "INSERT INTO academic_year(year_id, year_name, starts_on, ends_on, opens_at, deadline_at, status) "
                       "VALUES ('2026-2028', '重叠测试学年', '2026-10-01', '2027-09-30', "
                       "UTC_TIMESTAMP() - INTERVAL 1 DAY, UTC_TIMESTAMP() + INTERVAL 1 DAY, 'draft')")
        self.assertIn("学年日期区间不能与已有学年重叠", str(ctx.exception))

    def test_06_rule_matching_and_b1_formula(self):
        # 24级学生不能用25级规则的项目
        form = self.query(self.root, "SELECT form_id FROM application_form WHERE student_id = 'S001' AND year_id = %s", (YEAR,))[0][0]
        with self.assertRaises(connector.Error) as ctx:
            self.query(self.root, "INSERT INTO application_item(form_id, project_id, details, claimed_score, occurred_on) "
                                  "VALUES (%s, 201, '规则不匹配', 1, '2026-10-10')", (form,))
        self.assertIn("项目不属于该学生本年度的规则", str(ctx.exception))
        # B1：24级绩点×20，25级加权平均分×0.8
        rows = self.query(self.root,
                          "SELECT r.student_id, cs.component, cs.score FROM assessment_result r "
                          "JOIN component_score cs USING (result_id) "
                          "WHERE r.year_id = %s AND r.student_id IN ('S001','S006') AND cs.component = 'B1'", (HISTORY,))
        values = {row[0]: float(row[2]) for row in rows}
        self.assertEqual(values, {"S001": 78.0, "S006": 73.6})

    def test_07_login_exclusivity(self):
        with self.assertRaises(connector.Error) as ctx:
            self.query(self.root, "INSERT INTO reviewer(reviewer_id, reviewer_name, review_role, class_id, login_name) "
                                  "VALUES (91, '测试审核员', 'initial', 'IM01', 'sa_demo_s001')")
        self.assertIn("该登录名已绑定学生", str(ctx.exception))
        with self.assertRaises(connector.Error) as ctx:
            self.query(self.root, "INSERT INTO student(student_id, student_name, class_id, grade_year, login_name) "
                                  "VALUES ('S901', '测试学生', 'IM01', 2024, 'sa_demo_initial1')")
        self.assertIn("该登录名已绑定审核人员", str(ctx.exception))

    def test_08_student_self_service(self):
        history = self.call(self.student, "my_submission_history", HISTORY)[0][1]
        self.assertEqual([r[1] for r in history], [1])
        cols, rows = self.call(self.student, "my_evidence", HISTORY)[0]
        self.assertNotIn("file_body", cols)
        self.assertGreaterEqual(len(rows), 1)
        status = self.call(self.student, "my_form_status", YEAR)[0][1]
        self.assertEqual(status[0][1], "submitted")
        queue = self.call(self.initial, "review_queue", HISTORY, "completed")[0][1]
        self.assertEqual(len(queue), 2)  # 甲论文 + 己竞赛，均属 IM01
        progress = self.call(self.student, "my_progress")[0][1]
        self.assertEqual(len(progress), 1)

    def test_09_public_notice_and_quota(self):
        notice = self.query(self.student,
                            "SELECT student_id, grade_year, total_score, grade, rank_no FROM public_notice "
                            "WHERE year_id = %s ORDER BY grade_year, rank_no", (HISTORY,))
        self.assertEqual(len(notice), 10)
        by_grade = {}
        for row in notice:
            by_grade.setdefault(row[1], []).append(row)
        self.assertEqual([r[4] for r in by_grade[2024]], [1, 2, 3, 4, 5])
        self.assertEqual([r[4] for r in by_grade[2025]], [1, 2, 3, 4, 5])
        grades = {row[0]: row[3] for row in notice}
        self.assertEqual(grades["S001"], "优秀")
        self.assertEqual(grades["S006"], "优秀")
        self.assertEqual(grades["S003"], "不合格")
        self.assertEqual(grades["S008"], "不合格")
        self.assertEqual(sum(1 for value in grades.values() if value == "优秀"), 2)
        self.assertEqual(self.query(self.student, "SELECT COUNT(*) FROM public_notice WHERE year_id = %s", (YEAR,))[0][0], 0)
        with self.assertRaises(connector.Error):
            self.call(self.student, "publish_year", YEAR)

    def test_10_denial_log(self):
        item = self.query(self.root,
                          "SELECT i.item_id FROM application_item i JOIN application_form f USING (form_id) "
                          "WHERE f.student_id = 'S001' AND f.year_id = %s ORDER BY i.item_id LIMIT 1", (HISTORY,))[0][0]
        with self.assertRaises(connector.Error) as ctx:
            self.call(self.initial_other, "read_review_item", item)
        self.assertIn("无权访问此申报条目", str(ctx.exception))
        with self.assertRaises(connector.Error) as ctx:
            self.call(self.student_other, "read_review_item", item)
        self.assertIn("无权访问此申报条目", str(ctx.exception))
        rows = self.query(self.admin,
                          "SELECT login_name, reason FROM access_denied_log WHERE item_id = %s ORDER BY denied_id", (item,))
        self.assertEqual(rows, [("sa_demo_initial2", "班级范围或条目状态不符"),
                                ("sa_demo_s002", "账号未绑定审核人或条目不存在")])

    def test_11_review_item_diff(self):
        self.call(self.student_other, "save_form", YEAR, "约束测试：驳回重提")
        item = self.call(self.student_other, "save_item", YEAR, None, 101, "初稿", 2, "2026-10-10", "驳回重提论文", False, None)[0][1][0][0]
        self.call(self.student_other, "add_evidence", YEAR, item, "证明.txt", b"diff-proof")
        self.call(self.student_other, "submit_form", YEAR)
        self.call(self.initial, "review_item", item, "return", "请补充说明", None)
        self.call(self.student_other, "reopen_form", YEAR)
        self.call(self.student_other, "save_item", YEAR, item, 101, "补充后的说明", 3, "2026-10-10", "驳回重提论文", False, None)
        self.call(self.student_other, "submit_form", YEAR)
        cols, rows = self.call(self.initial, "review_item_diff", item)[0]
        self.assertEqual(len(rows), 1)
        row = dict(zip(cols, rows[0]))
        self.assertEqual(row["details_changed"], 1)
        self.assertEqual(row["claimed_changed"], 1)
        self.assertEqual(row["evidence_count_then"], row["evidence_count_now"])

    def test_12_abandon_flow(self):
        with self.assertRaises(connector.Error) as ctx:
            self.call(self.admin, "abandon_form", YEAR, "S002")
        self.assertIn("申报截止前不可作废表单", str(ctx.exception))
        self.query(self.root, "UPDATE academic_year SET status = 'review', deadline_at = UTC_TIMESTAMP() WHERE year_id = %s", (YEAR,))
        stalled = self.query(self.admin, "SELECT student_id FROM admin_stalled_forms WHERE year_id = %s", (YEAR,))
        self.assertIn(("S002",), stalled)
        result = self.call(self.admin, "abandon_form", YEAR, "S002")[0][1]
        self.assertEqual(result[0][1], "void")
        self.assertEqual(self.query(self.root, "SELECT status FROM application_item WHERE item_id = "
                                  "(SELECT MAX(item_id) FROM application_item WHERE form_id = "
                                  " (SELECT form_id FROM application_form WHERE student_id='S002' AND year_id=%s))", (YEAR,))[0][0], "withdrawn")
        self.query(self.root, "UPDATE academic_year SET status = 'open', deadline_at = UTC_TIMESTAMP() + INTERVAL 30 DAY WHERE year_id = %s", (YEAR,))
        self.assertEqual(self.query(self.root, "SELECT status FROM application_form WHERE student_id = 'S002' AND year_id = %s", (YEAR,))[0][0], "void")

    def test_13_events(self):
        self.assertEqual(self.query(self.root, "SELECT @@event_scheduler")[0][0], "ON")
        with self.root.cursor() as cur:
            cur.execute("SHOW EVENTS FROM student_assessment")
            events = cur.fetchall()
        self.assertEqual(sorted(r[1] for r in events), ["open_due_years", "review_due_years"])
        self.assertTrue(all(r[10] == "ENABLED" for r in events))

    def test_14_admin_audit(self):
        self.query(self.admin, "INSERT INTO class_group VALUES ('IM99', '审计测试班级')")
        self.query(self.admin, "UPDATE class_group SET class_name = '审计测试班级（改）' WHERE class_id = 'IM99'")
        self.query(self.admin, "DELETE FROM class_group WHERE class_id = 'IM99'")
        actions = self.query(self.admin, "SELECT action FROM admin_operation_log WHERE target_id = 'IM99' ORDER BY op_id")
        self.assertEqual([r[0] for r in actions], ["class_group:insert", "class_group:update", "class_group:delete"])
        self.assertGreaterEqual(self.query(self.admin, "SELECT COUNT(*) FROM admin_operation_log WHERE action = 'publish_year'")[0][0], 1)
        self.assertGreaterEqual(self.query(self.admin, "SELECT COUNT(*) FROM admin_operation_log WHERE action = 'abandon_form'")[0][0], 1)
        with self.assertRaises(connector.Error):
            self.query(self.admin, "SELECT file_body FROM evidence LIMIT 1")
        with self.assertRaises(connector.Error):
            self.query(self.admin, "INSERT INTO application_form(student_id, year_id) VALUES ('S001', %s)", (YEAR,))

    def test_15_publication_checksum(self):
        cols, rows = self.call(self.student, "verify_publication", HISTORY)[0]
        self.assertEqual(rows[0][4], 1)
        stored = rows[0][2]
        self.query(self.root, "UPDATE assessment_result SET total_score = total_score + 1 "
                              "WHERE student_id = 'S001' AND year_id = %s", (HISTORY,))
        self.assertEqual(self.call(self.student, "verify_publication", HISTORY)[0][1][0][4], 0)
        self.query(self.root, "UPDATE assessment_result SET total_score = total_score - 1 "
                              "WHERE student_id = 'S001' AND year_id = %s", (HISTORY,))
        rows = self.call(self.student, "verify_publication", HISTORY)[0][1]
        self.assertEqual(rows[0][4], 1)
        self.assertEqual(rows[0][2], stored)
        with self.assertRaises(connector.Error) as ctx:
            self.call(self.student, "verify_publication", YEAR)
        self.assertIn("该学年尚未公示", str(ctx.exception))
        with self.assertRaises(connector.Error) as ctx:
            self.call(self.student, "verify_publication", "9999-9999")
        self.assertIn("学年不存在", str(ctx.exception))

    def test_16_evidence_duplicates(self):
        item = self.query(self.root,
                          "SELECT i.item_id FROM application_item i JOIN application_form f USING (form_id) "
                          "WHERE f.student_id = 'S001' AND f.year_id = %s AND i.project_id = 101", (HISTORY,))[0][0]
        self.query(self.root, "INSERT INTO evidence(item_id, file_name, storage_location, file_body, active) "
                              "VALUES (%s, '重复证明.txt', 'dup-test-1', _binary 'Synthetic paper proof', TRUE)", (item,))
        cols, rows = self.call(self.initial, "check_evidence_duplicates", item)[0]
        self.assertNotIn("student_id", cols)
        for row in rows:
            self.assertEqual(int(row[cols.index("active_copies")]), 2)
        dup = self.query(self.admin, "SELECT total_copies, active_copies, distinct_items FROM evidence_duplicates")
        self.assertEqual(len(dup), 1)
        self.assertEqual([int(v) for v in dup[0]], [2, 2, 1])
        with self.assertRaises(connector.Error):
            self.call(self.student, "check_evidence_duplicates", item)

    def test_17_rule_version_chain(self):
        chain = self.query(self.admin, "SELECT rule_id, root_rule_id, depth, version_path "
                                       "FROM rule_version_chain ORDER BY rule_id")
        self.assertEqual(chain, [(1, 1, 1, "1"), (2, 2, 1, "2")])
        self.query(self.root, "INSERT INTO assessment_rule(rule_id, rule_name, version_no, cohort, b1_formula, "
                              "excellent_ratio, a_cap, b1_cap, formula_note, effective_on, parent_rule_id) "
                              "VALUES (3, '信息管理系学生素质综合测评（25级测试版）', '3.0-test', 'ge2025', "
                              "'weighted_x08', 0.2, 20, 80, '版本链测试', '2027-09-01', 2)")
        chain = self.query(self.admin, "SELECT rule_id, root_rule_id, depth, version_path "
                                       "FROM rule_version_chain ORDER BY rule_id")
        self.assertEqual(chain, [(1, 1, 1, "1"), (2, 2, 1, "2"), (3, 2, 2, "2->3")])
        with self.assertRaises(connector.Error) as ctx:
            self.query(self.root, "INSERT INTO assessment_rule(rule_id, rule_name, version_no, cohort, b1_formula, "
                                  "excellent_ratio, a_cap, b1_cap, formula_note, effective_on, parent_rule_id) "
                                  "VALUES (5, '自环规则', '5.0-test', 'ge2025', 'weighted_x08', 0.2, 20, 80, '自环', '2027-09-01', 5)")
        self.assertIn("Check constraint", str(ctx.exception))
        self.query(self.root, "DELETE FROM assessment_rule WHERE rule_id = 3")

    def test_18_status_change_log(self):
        def seq(etype, eid):
            return self.query(self.admin,
                              "SELECT old_status, new_status FROM status_change_log "
                              "WHERE entity_type = %s AND entity_id = %s ORDER BY change_id", (etype, str(eid)))
        s1form = self.query(self.root, "SELECT form_id FROM application_form WHERE student_id='S001' AND year_id=%s", (YEAR,))[0][0]
        s2form = self.query(self.root, "SELECT form_id FROM application_form WHERE student_id='S002' AND year_id=%s", (YEAR,))[0][0]
        self.assertEqual(seq("application_form", s1form), [("draft", "submitted")])
        self.assertEqual(seq("application_form", s2form),
                         [("draft", "submitted"), ("submitted", "draft"),
                          ("draft", "submitted"), ("submitted", "void")])
        self.assertEqual(seq("academic_year", YEAR), [("open", "review"), ("review", "open")])
        self.assertEqual(seq("academic_year", HISTORY), [("open", "review"), ("review", "published")])
        self.assertTrue(all(r[0] for r in self.query(self.admin, "SELECT changed_by FROM status_change_log")))
        before = self.query(self.admin, "SELECT COUNT(*) FROM status_change_log")[0][0]
        self.query(self.root, "UPDATE application_form SET modified_at = UTC_TIMESTAMP(6) WHERE form_id = %s", (s1form,))
        self.assertEqual(self.query(self.admin, "SELECT COUNT(*) FROM status_change_log")[0][0], before)

    # v11：AI 草稿读/写与学生材料正文的越权负例。用己（S006，IM01）的竞赛条目，
    # 与 test_10 的甲条目互不干扰；二班初审跨班、学生账号未绑定审核人均应被拒并留痕。

    def test_19_ai_draft_scope_denied(self):
        item = self.query(self.root,
                          "SELECT i.item_id FROM application_item i JOIN application_form f USING (form_id) "
                          "WHERE f.student_id = 'S006' AND f.year_id = %s ORDER BY i.item_id LIMIT 1", (HISTORY,))[0][0]
        # 二班初审（有 EXECUTE）跨班读/写一班 AI 草稿：被 lock_review_item 范围门拒绝并留痕
        with self.assertRaises(connector.Error) as ctx:
            self.call(self.initial_other, "web_ai_draft", item)
        self.assertIn("无权访问此申报条目", str(ctx.exception))
        with self.assertRaises(connector.Error) as ctx:
            self.call(self.initial_other, "web_save_ai_draft", item, "ai", "test-model", "v2",
                      "competition", "校级一等奖", None, None, None, 3, "校级", "一等奖", None, 1.0, 0.5, "越权测试", "")
        self.assertIn("无权访问此申报条目", str(ctx.exception))
        # 学生账号无 web_ai_draft 的 EXECUTE（A2 后仅授审核员），调用在子程序权限层即被拦截
        with self.assertRaises(connector.Error):
            self.call(self.student_other, "web_ai_draft", item)
        # 范围门越权失败在 ROLLBACK 之后补记（读、写共 2 条；学生那次是权限层拦截，不入此日志）
        rows = self.query(self.admin,
                          "SELECT login_name, reason FROM access_denied_log WHERE item_id = %s ORDER BY denied_id", (item,))
        self.assertEqual(rows, [("sa_demo_initial2", "班级范围或条目状态不符"),
                                ("sa_demo_initial2", "班级范围或条目状态不符")])
        # 越权写入未落盘：该条目不应产生任何 AI 草稿
        self.assertEqual(self.query(self.admin, "SELECT COUNT(*) FROM ai_review WHERE item_id = %s", (item,))[0][0], 0)

    def test_20_student_evidence_body_denied(self):
        # read_evidence 虽授 sa_student EXECUTE，但经 lock_review_item 拦截：
        # 学生账号未绑定审核人，读取材料正文（file_body）必被拒，只能走 my_evidence 看本人元数据。
        eid = self.query(self.root, "SELECT evidence_id FROM evidence ORDER BY evidence_id LIMIT 1")[0][0]
        with self.assertRaises(connector.Error) as ctx:
            self.call(self.student, "read_evidence", eid)
        self.assertIn("无权访问此申报条目", str(ctx.exception))
        with self.assertRaises(connector.Error) as ctx:
            self.call(self.student_other, "read_evidence", eid)
        self.assertIn("无权访问此申报条目", str(ctx.exception))

    # v14：基础分变更留痕（G2）、档案班级快照范围（G4）、B1 原始值上限。

    def test_21_base_score_change_log(self):
        # test_12 作废 S002 表单时把 NULL 基础分记 0，此处基线为 1 条。
        before = self.query(self.admin, "SELECT COUNT(*) FROM base_score_change_log")[0][0]
        # 范围校验读档案的班级快照：二班初审不能给一班学生录基础分。
        with self.assertRaises(connector.Error) as ctx:
            self.call(self.initial_other, "set_base_assessment", YEAR, "S001", 18.5, 4.0, 0, 0)
        self.assertIn("无权录入该班级基础分", str(ctx.exception))
        # B1 原始值上限：24 级绩点×20、封顶 80 分，故原始值上限为 4.000，4.1 会被换算校验拒绝。
        with self.assertRaises(connector.Error) as ctx:
            self.call(self.initial, "set_base_assessment", YEAR, "S001", 18.5, 4.1, 0, 0)
        self.assertIn("B1换算后超过规则满分", str(ctx.exception))
        self.call(self.initial, "set_base_assessment", YEAR, "S001", 18.5, 4.0, 0, 0)
        rows = self.query(self.admin,
                          "SELECT old_a_score, new_a_score, old_b1_input, new_b1_input, operator_login "
                          "FROM base_score_change_log WHERE student_id = 'S001' AND year_id = %s "
                          "ORDER BY change_id", (YEAR,))
        self.assertEqual(len(rows), 1)
        self.assertIsNone(rows[0][0])
        self.assertEqual(float(rows[0][1]), 18.5)
        self.assertIsNone(rows[0][2])
        self.assertEqual(float(rows[0][3]), 4.0)
        self.assertEqual(rows[0][4], "sa_demo_initial1")
        self.assertEqual(self.query(self.admin, "SELECT COUNT(*) FROM base_score_change_log")[0][0], before + 1)
        # 同值重录不产生日志噪音；不合格标记翻转才留痕。
        self.call(self.initial, "set_base_assessment", YEAR, "S001", 18.5, 4.0, 0, 0)
        self.assertEqual(self.query(self.admin, "SELECT COUNT(*) FROM base_score_change_log")[0][0], before + 1)
        self.call(self.initial, "set_base_assessment", YEAR, "S001", 18.5, 4.0, 1, 0)
        pairs = self.query(self.admin,
                           "SELECT old_a_failed, new_a_failed FROM base_score_change_log "
                           "WHERE student_id = 'S001' AND year_id = %s ORDER BY change_id", (YEAR,))
        self.assertEqual([(int(r[0]), int(r[1])) for r in pairs], [(0, 0), (0, 1)])
        self.call(self.initial, "set_base_assessment", YEAR, "S001", 18.5, 4.0, 0, 0)
        self.assertEqual(self.query(self.admin, "SELECT COUNT(*) FROM base_score_change_log")[0][0], before + 3)

    # v14（G3）：管理员更正已终审核定分（带审计、上限与公示冻结校验）。

    def test_22_admin_amend_final_score(self):
        item = self.query(self.root,
                          "SELECT i.item_id FROM application_item i JOIN application_form f USING (form_id) "
                          "WHERE f.student_id = 'S001' AND f.year_id = %s ORDER BY i.item_id LIMIT 1", (YEAR,))[0][0]
        with self.assertRaises(connector.Error):
            self.call(self.student, "admin_amend_final_score", item, 3.0, "越权测试")
        with self.assertRaises(connector.Error) as ctx:
            self.call(self.admin, "admin_amend_final_score", item, 4.0, "超过申报分")
        self.assertIn("终审核定分须介于零与申报分之间", str(ctx.exception))
        with self.assertRaises(connector.Error) as ctx:
            self.call(self.admin, "admin_amend_final_score", item, 3.0, "  ")
        self.assertIn("请填写更正原因", str(ctx.exception))
        result = self.call(self.admin, "admin_amend_final_score", item, 3.0, "录入笔误更正")[0][1]
        self.assertEqual([float(result[0][1]), float(result[0][2])], [3.5, 3.0])
        self.assertEqual(float(self.query(self.root, "SELECT final_score FROM application_item "
                                                    "WHERE item_id = %s", (item,))[0][0]), 3.0)
        detail = self.query(self.admin,
                            "SELECT detail FROM admin_operation_log WHERE action = 'amend_final_score' "
                            "ORDER BY op_id DESC LIMIT 1")[0][0]
        self.assertIn("3.50->3.00", detail)
        self.call(self.admin, "admin_amend_final_score", item, 3.5, "恢复原核定分")
        # 已公示学年冻结：历史学年的条目不可再改分（校验码已冻结）。
        hist_item = self.query(self.root,
                               "SELECT i.item_id FROM application_item i JOIN application_form f USING (form_id) "
                               "WHERE f.student_id = 'S001' AND f.year_id = %s AND i.status = 'approved' "
                               "ORDER BY i.item_id LIMIT 1", (HISTORY,))[0][0]
        with self.assertRaises(connector.Error) as ctx:
            self.call(self.admin, "admin_amend_final_score", hist_item, 1.0, "历史学年测试")
        self.assertIn("学年已公示，不可更正核定分", str(ctx.exception))

    # v14（G1/G3/G6）：截止后恢复被驳回条目（revision 递增）、公示完整性
    # 与同年级单规则守卫、豁免登记/撤销。

    def test_23_reinstate_and_publish_guards(self):
        self.call(self.student, "reopen_form", YEAR)
        self.call(self.student, "submit_form", YEAR)  # 第 2 轮提交
        i1, i2 = [r[0] for r in self.query(
            self.root,
            "SELECT item_id FROM application_item WHERE form_id = "
            "(SELECT form_id FROM application_form WHERE student_id = 'S001' AND year_id = %s) "
            "ORDER BY item_id", (YEAR,))]
        self.call(self.initial, "review_item", i1, "return", "材料不清晰", None)
        # 截止前不允许管理员恢复：应提示走学生撤回重提。
        with self.assertRaises(connector.Error) as ctx:
            self.call(self.admin, "admin_reinstate_item", i1, "提前恢复")
        self.assertIn("申报截止前请由学生自行撤回重提", str(ctx.exception))
        self.query(self.root, "UPDATE academic_year SET status = 'review', deadline_at = UTC_TIMESTAMP() "
                              "WHERE year_id = %s", (YEAR,))
        with self.assertRaises(connector.Error):
            self.call(self.publisher, "admin_reinstate_item", i1, "越权测试")
        result = self.call(self.admin, "admin_reinstate_item", i1, "管理员恢复：安排补充审核")[0][1]
        self.assertEqual(result[0][1], "initial_pending")
        with self.assertRaises(connector.Error) as ctx:
            self.call(self.admin, "admin_reinstate_item", i2, "非驳回条目")
        self.assertIn("只有被驳回的条目可恢复", str(ctx.exception))
        # 恢复后照常走完两级审核；同一轮同一阶段产生 revision=2 的审核记录。
        self.call(self.initial, "review_item", i1, "pass", None, 3.5)
        self.call(self.initial, "review_item", i2, "pass", None, 3)
        self.call(self.final, "review_item", i1, "pass", None, 3.5)
        self.call(self.final, "review_item", i2, "pass", None, 3)
        cols, rows = self.call(self.initial, "read_review_item", i1)[2]
        hist = [dict(zip(cols, r)) for r in rows]
        initial_rows = [h for h in hist if h["stage"] == "initial" and int(h["round_no"]) == 2]
        self.assertEqual([(h["decision"], int(h["revision"])) for h in initial_rows],
                         [("return", 1), ("pass", 2)])
        # G1：公示完整性守卫——存在未建档且未登记豁免的学生时拒绝公示。
        with self.assertRaises(connector.Error) as ctx:
            self.call(self.publisher, "publish_year", YEAR)
        self.assertIn("存在未建档且未登记豁免的学生", str(ctx.exception))
        with self.assertRaises(connector.Error) as ctx:
            self.call(self.admin, "admin_exempt_student", YEAR, "S001", "已建档学生")
        self.assertIn("该学生已建档，无需登记豁免", str(ctx.exception))
        for sid in ("S003", "S004", "S005", "S006", "S007", "S008", "S009", "S010"):
            self.call(self.admin, "admin_exempt_student", YEAR, sid, "约束测试：本年度不参评")
        self.assertEqual(self.query(self.admin, "SELECT COUNT(*) FROM assessment_exemption "
                                                "WHERE year_id = %s", (YEAR,))[0][0], 8)
        self.call(self.admin, "admin_unexempt_student", YEAR, "S010")
        self.assertEqual(self.query(self.admin, "SELECT COUNT(*) FROM assessment_exemption "
                                                "WHERE year_id = %s", (YEAR,))[0][0], 7)
        with self.assertRaises(connector.Error) as ctx:
            self.call(self.admin, "admin_unexempt_student", YEAR, "S010")
        self.assertIn("未登记豁免", str(ctx.exception))
        self.call(self.admin, "admin_exempt_student", YEAR, "S010", "约束测试：重新登记")
        acts = self.query(self.admin,
                          "SELECT action FROM admin_operation_log WHERE target_id = %s "
                          "AND action IN ('exempt_student', 'unexempt_student')", (YEAR,))
        self.assertEqual(len(acts), 10)  # 8 登记 + 1 撤销 + 1 重新登记
        # G6：同年级混用多个规则版本时拒绝公示。
        self.query(self.root, "UPDATE student_year_assessment SET rule_id = 2 "
                              "WHERE student_id = 'S002' AND year_id = %s", (YEAR,))
        with self.assertRaises(connector.Error) as ctx:
            self.call(self.publisher, "publish_year", YEAR)
        self.assertIn("同一年级存在多个规则版本", str(ctx.exception))
        self.query(self.root, "UPDATE student_year_assessment SET rule_id = 1 "
                              "WHERE student_id = 'S002' AND year_id = %s", (YEAR,))
        # 完整性通过后轮到 A/B1 检查：临时清空 S001 的 A 分制造未录满档案（S002 在 test_12 已记 0）。
        self.query(self.root, "UPDATE student_year_assessment SET a_score = NULL "
                              "WHERE student_id = 'S001' AND year_id = %s", (YEAR,))
        with self.assertRaises(connector.Error) as ctx:
            self.call(self.publisher, "publish_year", YEAR)
        self.assertIn("未录入 A/B1", str(ctx.exception))
        self.query(self.root, "UPDATE student_year_assessment SET a_score = 18.5 "
                              "WHERE student_id = 'S001' AND year_id = %s", (YEAR,))
        self.query(self.root, "UPDATE academic_year SET status = 'open', "
                              "deadline_at = UTC_TIMESTAMP() + INTERVAL 30 DAY WHERE year_id = %s", (YEAR,))

    # v14：基础分录入页返回 A 上限与 B1 原始值上限（按规则计算，含默认规则回退）。

    def test_24_web_base_scores_caps(self):
        cols, rows = self.call(self.initial, "web_base_scores", YEAR)[0]
        idx = {c: i for i, c in enumerate(cols)}
        by_id = {r[idx["student_id"]]: r for r in rows}
        s1 = by_id["S001"]  # 已建档，锁定 24 级规则（绩点×20）
        self.assertEqual(float(s1[idx["a_cap"]]), 20.0)
        self.assertEqual(float(s1[idx["b1_input_cap"]]), 4.0)
        self.assertEqual(s1[idx["b1_label"]], "平均绩点")
        cols, rows = self.call(self.initial_other, "web_base_scores", YEAR)[0]
        idx = {c: i for i, c in enumerate(cols)}
        by_id = {r[idx["student_id"]]: r for r in rows}
        s8 = by_id["S008"]  # 未建档，回退到入学年默认规则（加权平均分×0.8）
        self.assertEqual(float(s8[idx["a_cap"]]), 20.0)
        self.assertEqual(float(s8[idx["b1_input_cap"]]), 100.0)
        self.assertEqual(s8[idx["b1_label"]], "加权平均分")
        with self.assertRaises(connector.Error) as ctx:
            self.call(self.counselor, "web_base_scores", YEAR)
        self.assertIn("只有班级初审员", str(ctx.exception))

    # v14（G10）：公示时把从未提交的草稿表单统一作废；管理员直录基础分路径
    # （角色判定修复后）与公示后校验码完好性在同一新学年内验证。

    def test_25_publish_completes_drafts(self):
        y2 = "2027-2028"
        self.query(self.admin,
                   "INSERT INTO academic_year(year_id, year_name, starts_on, ends_on, opens_at, deadline_at, status) "
                   "VALUES (%s, '2027-2028 测评学年', '2027-09-01', '2028-08-31', "
                   "UTC_TIMESTAMP() - INTERVAL 2 DAY, UTC_TIMESTAMP() + INTERVAL 2 HOUR, 'open')", (y2,))
        self.call(self.student, "save_form", y2, "只存草稿不提交")
        self.call(self.student_other, "save_form", y2, "只存草稿不提交")
        # 管理员直接录基础分（不依赖初审绑定），每次都有变更留痕。
        self.call(self.admin, "set_base_assessment", y2, "S001", 19.0, 3.8, 0, 0)
        self.call(self.admin, "set_base_assessment", y2, "S002", 16.0, 3.0, 0, 0)
        ops = self.query(self.admin, "SELECT DISTINCT operator_login FROM base_score_change_log "
                                     "WHERE year_id = %s", (y2,))
        self.assertEqual(ops, [("sa_demo_admin",)])
        for sid in ("S003", "S004", "S005", "S006", "S007", "S008", "S009", "S010"):
            self.call(self.admin, "admin_exempt_student", y2, sid, "约束测试：不参评")
        # 结束申报：open→review 同一句允许把截止拉到当前时刻。
        self.query(self.root, "UPDATE academic_year SET status = 'review', deadline_at = UTC_TIMESTAMP() "
                              "WHERE year_id = %s", (y2,))
        self.call(self.publisher, "publish_year", y2)
        self.assertEqual(self.query(self.root, "SELECT status FROM academic_year WHERE year_id = %s", (y2,))[0][0],
                         "published")
        forms = self.query(self.root, "SELECT student_id, status FROM application_form "
                                      "WHERE year_id = %s ORDER BY student_id", (y2,))
        self.assertEqual(forms, [("S001", "void"), ("S002", "void")])
        results = self.query(self.root, "SELECT student_id, total_score FROM assessment_result "
                                        "WHERE year_id = %s ORDER BY student_id", (y2,))
        self.assertEqual([(r[0], float(r[1])) for r in results], [("S001", 95.0), ("S002", 76.0)])
        self.assertEqual(self.call(self.student, "verify_publication", y2)[0][1][0][4], 1)

    # v14（G11）：事件调度器兜底——手工开放已到时刻的草稿学年。

    def test_26_web_open_submissions(self):
        y3 = "2028-2029"
        self.query(self.admin,
                   "INSERT INTO academic_year(year_id, year_name, starts_on, ends_on, opens_at, deadline_at, status) "
                   "VALUES (%s, '2028-2029 测评学年', '2028-09-01', '2029-08-31', "
                   "UTC_TIMESTAMP() + INTERVAL 1 HOUR, UTC_TIMESTAMP() + INTERVAL 30 DAY, 'draft')", (y3,))
        with self.assertRaises(connector.Error) as ctx:
            self.call(self.publisher, "web_open_submissions", y3)
        self.assertIn("只有已到开放时刻的草稿学年可手工开放", str(ctx.exception))
        self.query(self.root, "UPDATE academic_year SET opens_at = UTC_TIMESTAMP() - INTERVAL 1 MINUTE "
                              "WHERE year_id = %s", (y3,))
        self.call(self.publisher, "web_open_submissions", y3)
        self.assertEqual(self.query(self.root, "SELECT status FROM academic_year WHERE year_id = %s", (y3,))[0][0],
                         "open")
        with self.assertRaises(connector.Error) as ctx:
            self.call(self.publisher, "web_open_submissions", y3)
        self.assertIn("只有已到开放时刻的草稿学年可手工开放", str(ctx.exception))


    # v15（R5）：同一篇论文最多一名通讯作者；撤销后名额释放；
    # 论文项目必填结构化字段，非论文项目不接受该字段。

    def test_27_one_corresponding_per_paper(self):
        y4 = "2029-2030"
        self.query(self.admin,
                   "INSERT INTO academic_year(year_id, year_name, starts_on, ends_on, opens_at, deadline_at, status) "
                   "VALUES (%s, '2029-2030 测评学年', '2029-09-01', '2030-08-31', "
                   "UTC_TIMESTAMP() - INTERVAL 1 DAY, UTC_TIMESTAMP() + INTERVAL 30 DAY, 'open')", (y4,))
        self.call(self.student, "save_form", y4, "通讯作者约束测试")
        self.call(self.student_other, "save_form", y4, "通讯作者约束测试")
        title = "多通讯作者约束测试论文"
        mine = self.call(self.student, "save_item", y4, None, 101, "本人为通讯作者", 2.4,
                         "2029-10-10", title, True, None)[0][1][0][0]
        # 第二名通讯作者被唯一索引拒绝
        with self.assertRaises(connector.Error) as ctx:
            self.call(self.student_other, "save_item", y4, None, 101, "本人也标通讯作者", 2.4,
                      "2029-10-10", title, True, None)
        self.assertIn("uq_one_corresponding", str(ctx.exception))
        # 同篇论文的非通讯作者不受限
        other = self.call(self.student_other, "save_item", y4, None, 101, "本人为第二作者", 1.0,
                          "2029-10-10", title, False, None)[0][1][0][0]
        # 论文项目缺结构化字段被拒
        with self.assertRaises(connector.Error) as ctx:
            self.call(self.student_other, "save_item", y4, None, 101, "缺论文题目", 1.0,
                      "2029-10-10", None, False, None)
        self.assertIn("论文项目须填写论文题目", str(ctx.exception))
        # 非论文项目不接受论文字段
        with self.assertRaises(connector.Error) as ctx:
            self.call(self.student_other, "save_item", y4, None, 104, "竞赛带论文字段", 1.0,
                      "2029-10-10", title, True, None)
        self.assertIn("非论文项目不接受论文题目", str(ctx.exception))
        # 撤销后名额释放，另一人可登记为通讯作者
        self.call(self.student, "withdraw_item", y4, mine)
        taken = self.call(self.student_other, "save_item", y4, other, 101, "改标通讯作者", 2.4,
                          "2029-10-10", title, True, None)[0][1][0][0]
        self.assertEqual(taken, other)

    # v15（R1）：审计表不设外键——被审计对象不存在时日志仍能写入。

    def test_28_audit_log_without_fk(self):
        # 外键约束与权限无关：root 写入孤儿记录成功即证明三个外键已移除。
        self.query(self.root,
                   "INSERT INTO privacy_access_log(reviewer_id, item_id, evidence_id) "
                   "VALUES (999999, 999999, 999999)")
        rows = self.query(self.admin,
                          "SELECT reviewer_id, item_id, evidence_id FROM privacy_access_log "
                          "WHERE reviewer_id = 999999")
        self.assertEqual(rows, [(999999, 999999, 999999)])
        self.query(self.root, "DELETE FROM privacy_access_log WHERE reviewer_id = 999999")
        # 审计表只经存储过程写入：管理员仅有 SELECT，直接 INSERT 应被拒。
        with self.assertRaises(connector.Error) as ctx:
            self.query(self.admin,
                       "INSERT INTO privacy_access_log(reviewer_id, item_id) VALUES (999998, 999998)")
        self.assertIn("INSERT command denied", str(ctx.exception))
        fks = self.query(self.root,
                         "SELECT COUNT(*) FROM information_schema.KEY_COLUMN_USAGE "
                         "WHERE TABLE_SCHEMA = 'student_assessment' AND TABLE_NAME = 'privacy_access_log' "
                         "AND REFERENCED_TABLE_NAME IS NOT NULL")
        self.assertEqual(fks[0][0], 0)


if __name__ == "__main__":
    unittest.main()