"""确定性规则计算的离线单元测试（不调用 DeepSeek）。"""
import unittest
from unittest import mock

import scoring


class ScoringRules(unittest.TestCase):
    def test_paper_first_author(self):
        score, _, _ = scoring._calculate("paper", {"venue": "JCR一区", "author_rank": 1, "author_count": 3})
        self.assertEqual(score, 3.6)

    def test_paper_other_authors_split(self):
        score, _, _ = scoring._calculate("paper", {"venue": "JCR一区", "author_rank": 2, "author_count": 3})
        self.assertEqual(score, 1.2)

    def test_paper_corresponding_author(self):
        # 通讯作者（导师第一）即便署名第二，仍按 60% 折算（v2 口径补齐）。
        score, _, _ = scoring._calculate("paper", {"venue": "JCR一区", "author_rank": 2,
                                                  "author_count": 3, "corresponding_author": True})
        self.assertEqual(score, 3.6)

    def test_paper_not_published_zero(self):
        score, _, _ = scoring._calculate("paper", {"venue": "JCR一区", "author_rank": 1,
                                                  "published_or_accepted": "否"})
        self.assertEqual(score, 0.0)

    def test_paper_unknown_venue_no_guess(self):
        score, _, human = scoring._calculate("paper", {"venue": "未知", "author_rank": 1})
        self.assertIsNone(score)
        self.assertTrue(human)

    def test_competition_team_split(self):
        score, _, _ = scoring._calculate("competition", {"in_moe_list": "是", "category": "A",
                                                         "award_level": "校级", "award_rank": "一等奖", "team_size": 2})
        self.assertEqual(score, 1.0)

    def test_competition_category_b_national(self):
        # B 类全国级走降档表（一等奖 2），区别于 A 类全国级（一等奖 3）。
        score_b, _, _ = scoring._calculate("competition", {"in_moe_list": "是", "category": "B",
                                                           "award_level": "全国级", "award_rank": "一等奖", "team_size": 1})
        score_a, _, _ = scoring._calculate("competition", {"in_moe_list": "是", "category": "A",
                                                           "award_level": "全国级", "award_rank": "一等奖", "team_size": 1})
        self.assertEqual(score_b, 2.0)
        self.assertEqual(score_a, 3.0)

    def test_competition_category_b_only_national(self):
        # 细则：B 类仅全国级获奖计分；B 类校级不予加分（v3 修正旧口径）。
        score, _, _ = scoring._calculate("competition", {"in_moe_list": "是", "category": "B",
                                                         "award_level": "校级", "award_rank": "一等奖", "team_size": 1})
        self.assertEqual(score, 0.0)

    def test_competition_not_in_moe_list_zero(self):
        score, _, _ = scoring._calculate("competition", {"in_moe_list": "否", "category": "A",
                                                         "award_level": "全国级", "award_rank": "一等奖"})
        self.assertEqual(score, 0.0)

    def test_patent_author_formula(self):
        score, _, _ = scoring._calculate("ip", {"ip_type": "发明专利", "granted": "是",
                                                "author_rank": 1, "author_count": 3})
        self.assertEqual(score, 1.0)

    def test_patent_pending_no_score(self):
        score, _, human = scoring._calculate("ip", {"ip_type": "发明专利", "granted": "未知",
                                                    "author_rank": 1, "author_count": 1})
        self.assertIsNone(score)
        self.assertTrue(human)

    def test_book_first_responsible(self):
        score, _, _ = scoring._calculate("book", {"book_type": "专著", "author_rank": 1, "author_count": 2})
        self.assertEqual(score, 5.0)

    def test_project_independent(self):
        score, _, _ = scoring._calculate("project", {"project_role": "学生独立"})
        self.assertEqual(score, 3.0)

    def test_project_provincial_is_other_half_point(self):
        # 回归：正文明确省部级的项目属"其它项目"0.5 分，不得命中国家级 1 分。
        score, _, _ = scoring._calculate("project", {"project_role": "参与本系教师课题", "project_level": "省部级"})
        self.assertEqual(score, 0.5)

    def test_project_national_one_point(self):
        score, _, _ = scoring._calculate("project", {"project_role": "参与本系教师课题", "project_level": "国家级"})
        self.assertEqual(score, 1.0)

    def test_project_unknown_level_no_guess(self):
        score, _, human = scoring._calculate("project", {"project_role": "参与本系教师课题", "project_level": "未知"})
        self.assertIsNone(score)
        self.assertTrue(human)

    def test_volunteer_rank_band(self):
        score, _, _ = scoring._calculate("volunteer", {"rank_band": "10%-20%"})
        self.assertEqual(score, 0.8)

    def test_social_work_clamped_to_range(self):
        score, _, human = scoring._calculate("social_work", {"position": "系部长/青协秘书长/团校秘书长/班长/团支书"}, 2.0)
        self.assertEqual(score, 1.5)
        self.assertTrue(human)

    def test_practice_off_list_event_provincial_cap(self):
        # 先例尺度：名录外赛事省部级上限 1.5，申报再高也截断。
        score, _, human = scoring._calculate("practice", {"practice_type": "名录外赛事", "event_level": "省部级"}, 3.0)
        self.assertEqual(score, 1.5)
        self.assertTrue(human)

    def test_practice_listed_fixed(self):
        score, _, human = scoring._calculate("practice", {"practice_type": "四项赛事第一名"})
        self.assertEqual(score, 1.0)
        self.assertFalse(human)

    def test_unknown_rule(self):
        score, _, _ = scoring._calculate("other", {})
        self.assertIsNone(score)


class PromptAssembly(unittest.TestCase):
    def _generate(self, cohort, ai_json):
        context = {"rule_key": "project", "cohort": cohort, "score_cap": 3, "claimed_score": 1,
                   "details": "参与本系教师主持的省部级课题", "project_name": "科研课题"}
        with mock.patch.object(scoring, "_chat", return_value=ai_json) as chat:
            draft = scoring.generate(context)
        return draft, chat.call_args[0][0]

    def test_full_rule_text_per_cohort(self):
        ai = '{"matched_rule":"project","project_role":"参与本系教师课题","project_level":"省部级","suggested_score":0.5,"confidence":0.9,"rationale":"省部级其它项目","needs_human":false}'
        draft, messages = self._generate("ge2025", ai)
        system = messages[0]["content"]
        self.assertIn("加权平均分×0.8", system)
        self.assertNotIn("平均绩点×20", system)
        self.assertIn("EMNLP", system)  # 往年裁定先例入 prompt
        self.assertIn("省部级最多加1.5分", system)
        self.assertEqual(draft["suggested_score"], 0.5)
        self.assertEqual(draft["source"], "hybrid")
        draft, messages = self._generate("le2024", ai)
        self.assertIn("平均绩点×20", messages[0]["content"])

    def test_provincial_regression_end_to_end(self):
        # AI 若误报国家级，封闭枚举复算仍按枚举值；此处验证枚举省部级→0.5 且不再子串匹配。
        ai = '{"matched_rule":"project","project_role":"参与本系教师课题","project_level":"省部级","suggested_score":1,"confidence":0.9,"rationale":"x","needs_human":false}'
        draft, _ = self._generate("le2024", ai)
        self.assertEqual(draft["suggested_score"], 0.5)

    def test_missing_enum_flags_human(self):
        ai = '{"matched_rule":"project","project_role":"参与本系教师课题","project_level":"未知","suggested_score":1,"confidence":0.9,"rationale":"看不到级别","needs_human":false}'
        draft, _ = self._generate("le2024", ai)
        self.assertTrue(draft["needs_human"])
        self.assertLessEqual(draft["confidence"], 0.3)
        self.assertIn("需人工核定", draft["rationale"])


class EvidenceText(unittest.TestCase):
    def test_txt(self):
        self.assertEqual(scoring.extract_text("证明.txt", "省部级立项".encode("utf-8")), "省部级立项")

    def test_image_skipped(self):
        self.assertEqual(scoring.extract_text("证书.png", b"\x89PNG"), "")

    def test_docx(self):
        import io
        import zipfile
        buffer = io.BytesIO()
        with zipfile.ZipFile(buffer, "w") as package:
            package.writestr("word/document.xml",
                             '<w:document><w:p><w:r><w:t>省部级课题</w:t></w:r></w:p></w:document>')
        self.assertIn("省部级课题", scoring.extract_text("证明.docx", buffer.getvalue()))


if __name__ == "__main__":
    unittest.main()