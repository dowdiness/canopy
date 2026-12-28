import json
import unittest

if __package__:
    from .mine import classify, scan
else:
    from mine import classify, scan


def event(kind, **payload):
    return json.dumps({"type": kind, "payload": payload}).encode()


class MiningTest(unittest.TestCase):
    def test_explicit_failure_and_text_only(self):
        for output in (
            "Process exited with code 2\nOutput:\nNo such file or directory",
            '{"output":"No such file or directory","metadata":{"exit_code":1}}',
            [{"text": '{"exit_code":2,"output":"No such file or directory"}'}],
        ):
            self.assertEqual(classify(output), ({"Missing path"}, True))
        self.assertEqual(classify([{"text": "No such file or directory"}]),
                         ({"Missing path"}, False))
        self.assertFalse(classify('{"output":"error","exit_code":0}')[1])

    def test_distinct_sessions_ignore_prompts_and_duplicate_signals(self):
        output = event("response_item", type="custom_tool_call_output", output=[
            {"text": "Script failed\n"}, {"text": "apply_patch verification failed"}
        ])
        lines = [
            event("session_meta", id="s", cwd="/src/canopy/.worktrees/fix"),
            event("response_item", type="message", content="call_output command not found"),
            output, output, b'{"type":"session_meta"',
        ]
        self.assertEqual(scan(lines), ("s", True, {"Patch context"}, {"Patch context"}, 1, 2, 2))
        self.assertFalse(scan([event("session_meta", id="s", cwd="/src/canopy-old")])[1])
