"""Offline regression tests. No profile, daemon, credentials or paid clients."""
import hashlib
import runpy
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

m = runpy.run_path(str(Path(__file__).with_name('dynamic.py')))


class DynamicReviewTests(unittest.TestCase):
    def test_tool_envelope(self):
        for name in ['readToolCall', 'grepToolCall', 'globToolCall']:
            event = {'metadata': {}, name: {'args': {'path': 'local'}}, 'toolCallId': 'id'}
            self.assertEqual(m['tool_name'](event), name)
        with self.assertRaises(ValueError):
            m['tool_name']({'readToolCall': {}, 'writeToolCall': {}})

    def test_only_fingerprint_in_plan(self):
        task = 'перевір кількість: "$HOME" && echo заголовок'
        digest = hashlib.sha256(task.encode()).hexdigest()
        slug = 'voice123456abcdef'
        plan = m['plan'](slug, 'a'*40, digest)
        self.assertNotIn(task, plan)
        self.assertEqual(plan.count(digest), 3)
        self.assertEqual(plan.count('attempts: 1'), 3)
        self.assertIn('parallel: 2', plan)
        self.assertIn('needs: ['+slug+'-01, '+slug+'-02]', plan)
        self.assertIn('finish: none', plan)
        self.assertNotIn('check:', plan)

    def test_task_validation(self):
        for invalid in [b'', b'   ', b'review\ncheck: true', b'bad\x00text', b'x'*1200]:
            with self.assertRaises(ValueError):
                m['valid_task'](invalid)

    def test_skill_selection_and_quotes(self):
        with TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            skill = root/'.cursor/skills/group/test/SKILL.md'
            skill.parent.mkdir(parents=True)
            skill.write_text('Heading\nChoose a relevant rule.\n')
            link = root/'.cursor/skills/other/SKILL.md'
            link.parent.mkdir(parents=True)
            link.symlink_to(skill)
            self.assertEqual(list(m['skills'](root)), ['test'])
            self.assertEqual(m['locate'](skill, 'Choose a relevant rule.'), 2)
            with self.assertRaises(ValueError):
                m['locate'](skill, 'Invented skill rule')
            with self.assertRaises(ValueError):
                m['relative'](root, '../other')
            changed = m['skills'](root)
            skill.write_text('Changed after preparation')
            self.assertNotEqual(m['skills'](root), changed)


if __name__ == '__main__':
    unittest.main()
