"""scripts/janitor.py: the decisions over scripted readings, and whole passes
against a fake gh, git, tmux, curl and claude with the PM's bridge played by a
loopback HTTP server. No network beyond loopback, no repository, no session.

    scripts/tests/janitor-test.sh
"""
import http.server
import importlib.util
import json
import os
import re
import shutil
import signal
import socket
import socketserver
import stat
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from datetime import datetime, timedelta, timezone

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.environ.get("SCRIPT", os.path.join(HERE, "..", "janitor.py"))
spec = importlib.util.spec_from_file_location("janitor", SCRIPT)
janitor = importlib.util.module_from_spec(spec)
spec.loader.exec_module(janitor)

NOW = datetime(2026, 9, 26, 20, 0, tzinfo=timezone.utc)
HEAD = "abc1234def5678"
LONG_MAIN = "def5678" + "0" * 33


def ago(td):
    return (NOW - td).strftime("%Y-%m-%dT%H:%M:%SZ")


def lately(td):
    """A time td before the clock a whole pass runs on. A line says an age in whole
    hours from two hours on, and the age of a fixed time, `ago`'s, turns over once an
    hour by the real clock. Passes whose lines are to fold into one take their times
    from here, once for all of them and at a half hour past two or more, so no
    turnover comes between them."""
    return (datetime.now(timezone.utc) - td).strftime("%Y-%m-%dT%H:%M:%SZ")


def run_at(since, conclusion="success", id=99, number=7):
    """A completed run created `since` ago by the real clock, last updated ten minutes after."""
    return {"id": id, "status": "completed", "conclusion": conclusion, "created_at": lately(since),
            "updated_at": lately(since - timedelta(minutes=10)), "pull_requests": [{"number": number}]}


def pr(**kw):
    d = {"number": 7, "title": "x", "isDraft": False, "headRefName": "buddy/x", "headRefOid": HEAD,
         "updatedAt": ago(timedelta(hours=1)), "body": "- [x] suite", "baseRefName": "main", "labels": []}
    d.update(kw)
    return d


def run(conclusion="success", status="completed", since=timedelta(minutes=30), number=7):
    return {"id": 99, "status": status, "conclusion": conclusion, "created_at": ago(since + timedelta(minutes=20)),
            "updated_at": ago(since), "pull_requests": [{"number": number}]}


def job(name, conclusion, failed_step=None, i=1, step_conclusion="failure"):
    steps = [{"name": "Set up job", "conclusion": "success"}]
    if failed_step:
        steps.append({"name": failed_step, "conclusion": step_conclusion})
    return {"id": i, "name": name, "conclusion": conclusion, "steps": steps}


def jobs(**concl):
    """jobs(test="success", codex=("failure", "Run Codex"), reviewer_ran="failure"): ids count from 1 in the order given."""
    out = []
    for i, (n, c) in enumerate(concl.items(), 1):
        if isinstance(c, tuple):
            out.append(job(n, c[0], c[1], i))
        else:
            out.append(job(n, c, None, i))
    return out


def issue(number, title="x", age=timedelta(hours=1), labels=(), comments=0, **kw):
    d = {"number": number, "title": title, "createdAt": ago(age), "updatedAt": ago(age),
         "labels": {"nodes": [{"name": l} for l in labels], "pageInfo": {"hasNextPage": False}}, "comments": {"totalCount": comments}}
    d.update(kw)
    return d


BOX = "on the phone, `topo log` answers lines within a few seconds"


def build(number=3, checks=(("log", 7, HEAD[:7], BOX),), title="Build 404650 (21b2755)"):
    body = "Dev build 404650.\n\n" + "".join(
        f"## check: {name}\npr: samdu/topo#{n} at {head}\nbox: {box}\n\nRun `topo log` and say what it printed.\n\n"
        for name, n, head, box in checks)
    return {"number": number, "title": title, "body": body}


def result(check="log", status="pass", device='iPhone 15 Pro, "Sam\'s iPhone"', author="samdu", at=10, assoc="OWNER", body=None):
    if body is None:
        body = f"## result: {check}\n" + (f"device: {device}\n" if device else "") + (f"status: {status}\n" if status else "") \
               + "\n```\nraw output\n```\n"
    return {"author": {"login": author}, "authorAssociation": assoc, "body": body, "createdAt": ago(timedelta(minutes=60 - at)),
            "url": f"https://github.com/samdu/topo-link/issues/3#issuecomment-{at}"}


def boxed(need="", box=BOX, **kw):
    return pr(body=f"- [x] suite\n- [ ] device{need}: {box}\n- [ ] device: another thing only a phone shows\n", **kw)


def kinds(wants):
    return [w["kind"] + ":" + ("draft" if w["key"].startswith("draft:") else w["key"].split(":")[1])
            if w["kind"] == "report" else w["kind"] for w in wants]


def job_id(js, name):
    return next(j["id"] for j in js if j["name"] == name)


class Decisions(unittest.TestCase):
    def test_a_green_ready_pr_is_merged_at_its_head(self):
        w = janitor.decide_pr(pr(), run(), jobs(test="success"), {}, NOW)
        self.assertEqual(kinds(w), ["merge"])
        self.assertEqual(w[0]["head"], HEAD)

    def test_a_green_pr_is_merged_on_the_first_pass_that_reads_it(self):
        for since in (timedelta(0), timedelta(minutes=1), timedelta(minutes=3)):
            w = janitor.decide_pr(pr(), run(since=since), jobs(test="success"), {}, NOW)
            self.assertEqual(kinds(w), ["merge"], since)

    def test_an_unchecked_box_is_reported_and_never_merged(self):
        w = janitor.decide_pr(pr(body="- [x] suite\n- [ ] device: the phone"), run(), [], {}, NOW)
        self.assertEqual(kinds(w), ["report:boxes"])

    def test_a_held_pr_is_not_said_for_its_unticked_box_or_for_sitting_at_any_head(self):
        held = [{"name": janitor.HELD}]
        for head in (HEAD, "fedcba9" + "1" * 33):
            w = janitor.decide_pr(pr(headRefOid=head, labels=held, updatedAt=ago(timedelta(hours=5)),
                                     body="- [x] suite\n- [ ] device: the phone"), run(), [], {}, NOW)
            self.assertEqual(w, [], head)
            w = janitor.decide_pr(pr(headRefOid=head, labels=held), run("failure"), jobs(select="success", test="failure"), {}, NOW)
            self.assertEqual(w, [], head)
        w = janitor.decide_pr(pr(labels=held), run(), jobs(test="success"), {}, NOW)
        self.assertEqual(kinds(w), ["merge"], "a hold silences lines; the merge gate is the boxes'")

    def test_a_pr_that_changes_its_own_validation_is_reported_and_never_merged(self):
        for path in (".github/workflows/pr-validate.yaml", ".github/workflows/new.yaml",
                     "scripts/review-prompt.sh", "scripts/ci-select-suites.sh"):
            w = janitor.decide_pr(pr(), run(), [], {}, NOW, files=["Apps/x.swift", path])
            self.assertEqual(kinds(w), ["report:own"], path)
        w = janitor.decide_pr(pr(), run(), [], {}, NOW, files=["scripts/janitor.py", "docs/x.md"])
        self.assertEqual(kinds(w), ["merge"])

    def test_files_that_could_not_be_read_merge_nothing(self):
        w = janitor.decide_pr(pr(), run(), [], {}, NOW, files=None)
        self.assertEqual(kinds(w), ["report:files"])

    def test_a_pr_not_on_main_is_not_merged(self):
        self.assertEqual(janitor.decide_pr(pr(baseRefName="release"), run(), [], {}, NOW), [])

    def test_the_label_rule_holds_and_an_unreadable_rule_merges_nothing(self):
        self.assertEqual(janitor.decide_pr(pr(), run(), [], {}, NOW, require_label=True), [])
        w = janitor.decide_pr(pr(labels=[{"name": "automerge"}]), run(), [], {}, NOW, require_label=True)
        self.assertEqual(kinds(w), ["merge"])
        w = janitor.decide_pr(pr(), run(), [], {}, NOW, require_label=None)
        self.assertEqual(kinds(w), ["report:label"])

    def test_a_draft_wants_nothing_however_old_and_whatever_its_run(self):
        self.assertEqual(janitor.decide_pr(pr(isDraft=True, updatedAt=ago(timedelta(minutes=5))), None, [], {}, NOW), [])
        self.assertEqual(janitor.decide_pr(pr(isDraft=True, updatedAt=ago(timedelta(days=3))), None, [], {}, NOW), [])
        self.assertEqual(janitor.decide_pr(pr(isDraft=True), run(), jobs(test="success"), {}, NOW), [])
        j = jobs(test="success", reviewer_ran="failure", review_gate="failure")
        self.assertEqual(janitor.decide_pr(pr(isDraft=True), run("failure"), j, {}, NOW), [], "a draft's missing verdict is not rerun")
        j = jobs(test="success", codex="skipped", reviewer_ran="success", review_gate="failure")
        self.assertEqual(janitor.decide_pr(pr(isDraft=True), run("failure"), j, {}, NOW), [], "codex skipped on a draft: no verdict")

    def test_a_draft_whose_head_the_reviewer_blocked_is_reported(self):
        j = jobs(test="success", codex="success", post_feedback="success", reviewer_ran="success", review_gate="failure")
        w = janitor.decide_pr(pr(isDraft=True), run("failure"), j, {}, NOW)
        self.assertEqual(kinds(w), ["report:verdict"])
        self.assertIn(f"blocked {HEAD[:7]}, and it is back to draft", w[0]["text"])
        self.assertEqual(janitor.decide_pr(pr(isDraft=True), run("success"), jobs(test="success", codex="success",
                         reviewer_ran="success", review_gate="success"), {}, NOW), [], "a passing verdict says nothing")
        self.assertEqual(janitor.decide_pr(pr(isDraft=True), run(None, status="in_progress"), [], {}, NOW), [])

    def test_a_pr_fingerprint_moves_with_the_pr_and_not_with_time_or_a_comment(self):
        j = jobs(test="success", reviewer_ran="success", review_gate="failure")
        fp = lambda p=None, r=None, jj=None, conds=("verdict",): janitor.pr_fingerprint(p or pr(), r or run("failure"), j if jj is None else jj, conds)
        same = fp()
        self.assertEqual(fp(pr(updatedAt=ago(timedelta(days=2)), title="renamed")), same, "a comment, an age and a title move nothing")
        self.assertEqual(fp(r=run("failure", since=timedelta(days=2))), same)
        self.assertEqual(fp(conds=("verdict", "idle")), same, "having sat is not a change")
        for what, other in (("a new commit", fp(pr(headRefOid="fffffff0000"))),
                            ("a box ticked", fp(pr(body="- [x] suite\n- [ ] device: phone"))),
                            ("a label", fp(pr(labels=[{"name": "automerge"}]))),
                            ("the review decision", fp(pr(reviewDecision="APPROVED"))),
                            ("the run's conclusion", fp(r=run("cancelled"))),
                            ("a check flipped", fp(jj=jobs(test="failure", reviewer_ran="success", review_gate="failure"))),
                            ("another condition", fp(conds=("verdict", "red")))):
            self.assertNotEqual(other, same, what)

    def test_an_issue_fingerprint_is_its_labels_and_its_updated_at(self):
        fp = lambda **kw: janitor.decide_issues([issue(1, **kw)], NOW)[0][0]["fp"]
        same = fp()
        self.assertEqual(fp(title="renamed", createdAt=ago(timedelta(hours=1))), same)
        self.assertNotEqual(fp(labels=["bug"]), same)
        self.assertNotEqual(fp(updatedAt=ago(timedelta(minutes=1))), same)
        wants, keep, bad = janitor.decide_issues([dict(issue(2), updatedAt=None), {k: v for k, v in issue(3).items() if k != "updatedAt"}], NOW)
        self.assertEqual((wants, bad), ([], ["#2", "#3"]), "an issue with no updated-at is malformed")

    def test_the_digest_names_prs_with_what_holds_and_issues_by_number(self):
        line = janitor.digest_line({"pr:12": "boxes", "pr:7": "verdict, idle", "issue:40": "", "issue:9": ""})
        self.assertEqual(line, "still standing, unchanged since it was said: #7 (verdict, idle), #12 (boxes); untriaged issues #9, #40.")
        self.assertEqual(janitor.digest_line({"issue:9": ""}, first=True),
                         "first pass with no record of what was said; standing now: untriaged issue #9.")
        many = janitor.digest_line({f"issue:{i}": "" for i in range(janitor.DIGEST_NAMES + 3)})
        self.assertIn(" and 3 more.", many)

    def test_a_state_file_of_the_wrong_shape_is_a_first_run(self):
        with tempfile.TemporaryDirectory() as d:
            p = os.path.join(d, "state.json")
            self.assertEqual(janitor.load_state(p), {})
            for text in ("{not json", "[1, 2]", "null", '"x"'):
                with open(p, "w") as f:
                    f.write(text)
                self.assertEqual(janitor.load_state(p), {}, text)
            with open(p, "w") as f:
                json.dump({"reported": {"pr:7": "abc"}, "seeded": {"prs": True}, "rerun": {"7:h": {}}, "fired": [], "pending": "x"}, f)
            self.assertEqual(janitor.load_state(p), {"rerun": {"7:h": {}}}, "a record that is not whole goes, and what was done stays")

    def test_a_run_in_progress_wants_nothing(self):
        self.assertEqual(janitor.decide_pr(pr(), run(None, status="in_progress"), [], {}, NOW), [])
        self.assertEqual(janitor.decide_pr(pr(), run("failure", status="queued"), [], {}, NOW), [])

    def test_no_verdict_is_rerun_once_per_head_then_reported(self):
        j = jobs(test="success", codex=("failure", "Run Codex"), reviewer_ran="failure", review_gate="success")
        w = janitor.decide_pr(pr(), run("failure"), j, {}, NOW)
        self.assertEqual(kinds(w), ["rerun"])
        self.assertEqual((w[0]["run_id"], w[0]["key"]), (99, f"7:{HEAD}"))
        state = {"rerun": {f"7:{HEAD}": {"run": 99}}}
        w = janitor.decide_pr(pr(), run("failure"), j, state, NOW)
        self.assertEqual(kinds(w), ["report:red"])
        self.assertNotIn("reruns it no more", w[0]["text"], "codex red with no time read: the allowance rerun may come")
        self.assertIn("no verdict", w[0]["text"])
        self.assertIn("(codex, reviewer_ran)", w[0]["text"], "the second red names its red jobs")

    def test_a_spent_rerun_is_spent_once_more_when_the_allowance_is_back(self):
        """A reviewer at its allowance fails with no verdict; its log said when the allowance is back."""
        j = jobs(test="success", codex=("failure", "Run Codex"), reviewer_ran="failure", review_gate="success")
        spent = {"rerun": {f"7:{HEAD}": {"run": 99}}}
        r = run("failure", since=timedelta(minutes=30))
        self.assertEqual(kinds(janitor.decide_pr(pr(), r, j, spent, NOW)), ["report:red"], "no time read yet")
        later = dict(spent, allowance={f"7:{HEAD}": (NOW + timedelta(minutes=5)).isoformat()})
        w = janitor.decide_pr(pr(), r, j, later, NOW)
        self.assertEqual(kinds(w), ["report:red"])
        self.assertIn("it is rerun once more after 2026-09-26 20:05Z, when the reviewer's allowance is back", w[0]["text"])
        state = dict(spent, allowance={f"7:{HEAD}": (NOW - timedelta(minutes=1)).isoformat()})
        w = janitor.decide_pr(pr(), r, j, state, NOW)
        self.assertEqual(kinds(w), ["rerun"])
        self.assertEqual((w[0]["key"], w[0]["job"]), (f"7:allowance:{HEAD}", "codex"))
        self.assertIn("the reviewer's allowance was back at 2026-09-26 19:59Z", w[0]["text"])
        state["rerun"][f"7:allowance:{HEAD}"] = {"run": 99}
        w = janitor.decide_pr(pr(), r, j, state, NOW)
        self.assertEqual(kinds(w), ["report:spent"], "once per head, and handed on")
        self.assertIn("The janitor reruns it no more", w[0]["text"])
        said = janitor.pr_fingerprint(pr(), r, j, ["red"], state["allowance"][f"7:{HEAD}"])
        self.assertNotEqual(janitor.pr_fingerprint(pr(), r, j, ["spent"], state["allowance"][f"7:{HEAD}"]), said,
                            "the hand-on is said though the jobs and the allowance read as before")
        w = janitor.decide_pr(pr(), r, j, {"allowance": state["allowance"]}, NOW)
        self.assertEqual((kinds(w), w[0]["key"]), (["rerun"], f"7:{HEAD}"), "the first rerun is the ordinary one")

    def test_the_allowance_is_read_from_codexs_own_words(self):
        failed = datetime(2026, 12, 5, 21, 33, 30, tzinfo=timezone.utc)
        line = lambda stamp, when: (f"{stamp} \x1b[31mERROR: You\u2019ve hit your usage limit. Upgrade to Pro (https://chatgpt.com/explore/pro), "
                                    f"visit https://chatgpt.com/settings/usage to purchase more credits or try again at {when}.\x1b[0m")
        back = janitor.allowance_back
        self.assertEqual(back("noise\n" + line("2026-12-05T21:33:11.3130859Z", "10:41 PM") + "\nmore", failed),
                         datetime(2026, 12, 5, 22, 41, tzinfo=timezone.utc))
        self.assertEqual(back(line("2026-12-05T23:50:00.0Z", "10:41 PM"), failed), datetime(2026, 12, 6, 22, 41, tzinfo=timezone.utc),
                         "a time already past on the line's own clock is tomorrow's")
        self.assertEqual(back(line("", "1:05 AM").strip(), failed), datetime(2026, 12, 6, 1, 5, tzinfo=timezone.utc),
                         "with no timestamp, the time after the run failed")
        self.assertEqual(back(line("2026-12-05T21:33:11Z", "Dec 8th, 2026 10:41 PM"), failed), datetime(2026, 12, 8, 22, 41, tzinfo=timezone.utc))
        self.assertEqual(back(line("2026-12-05T21:33:11Z", "December 8, 2026 9:00 AM"), failed), datetime(2026, 12, 8, 9, 0, tzinfo=timezone.utc))
        self.assertEqual(back(line("2026-12-05T21:33:11Z", "11:00 PM") + "\n" + line("2026-12-05T21:40:00Z", "11:30 PM"), failed),
                         datetime(2026, 12, 5, 23, 30, tzinfo=timezone.utc), "the last such line")
        for log in ("", None, "ERROR: You've hit your usage limit.", line("2026-12-05T21:33:11Z", "soon"),
                    "::error::CODEX_AUTH_JSON secret is unset; the reviewer has no login."):
            self.assertIsNone(back(log, failed), log)

    def test_a_red_outside_the_reviewer_chain_holds_the_rerun(self):
        for outside in ("select", "test", "a_job_nobody_knows"):
            for how in janitor.NOT_GREEN:
                j = jobs(**{outside: how}, codex="failure", reviewer_ran="failure", review_gate="failure")
                self.assertEqual(kinds(janitor.decide_pr(pr(), run("failure"), j, {}, NOW)), ["report:idle"], f"{outside} {how}")
                self.assertEqual(janitor.decide_pr(pr(updatedAt=ago(timedelta(minutes=20))), run("failure"), j, {}, NOW), [], f"{outside} {how}")
        j = jobs(select="failure", test="failure")
        self.assertNotIn("rerun", kinds(janitor.decide_pr(pr(), run("failure"), j, {}, NOW)), "nor with the reviewer never reached")

    def test_the_rerun_is_one_job_the_first_of_the_chain_that_did_not_pass(self):
        j = jobs(select="success", test="success", review_cap="success", codex="failure",
                 post_feedback="skipped", reviewer_ran="failure", review_gate="failure")
        w = janitor.decide_pr(pr(), run("failure"), j, {}, NOW)
        self.assertEqual(kinds(w), ["rerun"], "the reviewer chain red on its own is no verdict")
        self.assertEqual((w[0]["job"], w[0]["job_id"]), ("codex", job_id(j, "codex")))
        self.assertEqual(set(w[0]), {"kind", "key", "run_id", "job_id", "job", "number", "text"})
        self.assertIn("reran codex of #7 (buddy/x) (run 99)", w[0]["text"])
        # The chain's order decides, not the order the jobs were answered in.
        w = janitor.decide_pr(pr(), run("failure"), j[::-1], {}, NOW)
        self.assertEqual((w[0]["job"], w[0]["job_id"]), ("codex", job_id(j, "codex")))

    def test_a_cancelled_codex_is_rerun_at_codex(self):
        # Cancelled out of its concurrency group's queue: no verdict, and codex is the job rerun.
        j = jobs(test="success", review_cap="success", codex="cancelled", post_feedback="skipped",
                 reviewer_ran="failure", review_gate="failure")
        w = janitor.decide_pr(pr(), run("failure"), j, {}, NOW)
        self.assertEqual(kinds(w), ["rerun"], "a cancelled codex under a reviewer that never ran is no verdict")
        self.assertEqual((w[0]["job"], w[0]["job_id"]), ("codex", job_id(j, "codex")))

    def test_a_red_test_is_never_rerun_and_is_reported_idle_in_time(self):
        # A suite status missing or failed on the head: the reviewer chain is red behind it.
        j = jobs(select="success", test="failure", reviewer_ran="failure", review_gate="failure")
        w = janitor.decide_pr(pr(updatedAt=ago(timedelta(minutes=20))), run("failure"), j, {}, NOW)
        self.assertEqual(w, [])
        w = janitor.decide_pr(pr(), run("failure"), j, {}, NOW)
        self.assertEqual(kinds(w), ["report:idle"])
        self.assertIn("(test, reviewer_ran, review_gate)", w[0]["text"])
        w = janitor.decide_pr(pr(), run("failure"), jobs(test="failure"), {}, NOW)
        self.assertEqual(kinds(w), ["report:idle"], "red on its own, the reviewer skipped")

    def test_a_red_run_is_left_to_settle_before_a_rerun(self):
        j = jobs(test="success", codex="failure", reviewer_ran="failure")
        self.assertEqual(janitor.decide_pr(pr(), run("failure", since=timedelta(minutes=2)), j, {}, NOW), [])
        self.assertEqual(kinds(janitor.decide_pr(pr(), run("failure", since=janitor.SETTLE + timedelta(minutes=1)), j, {}, NOW)), ["rerun"])

    def test_a_new_head_is_rerun_again(self):
        j = jobs(test="success", codex="failure", reviewer_ran="failure")
        w = janitor.decide_pr(pr(headRefOid="fffffff0000"), run("failure"), j, {"rerun": {f"7:{HEAD}": {}}}, NOW)
        self.assertEqual(kinds(w), ["rerun"])
        self.assertEqual(w[0]["key"], "7:fffffff0000")

    def test_a_blocking_verdict_is_reported_at_once_never_rerun_and_idle_in_time(self):
        j = jobs(test="success", reviewer_ran="success", review_gate="failure")
        w = janitor.decide_pr(pr(updatedAt=ago(timedelta(minutes=20))), run("failure"), j, {}, NOW)
        self.assertEqual(kinds(w), ["report:verdict"])
        w = janitor.decide_pr(pr(), run("failure"), j, {}, NOW)
        self.assertEqual(kinds(w), ["report:verdict", "report:idle"])
        self.assertIn("review_gate", w[1]["text"])

    def test_the_review_cap_is_reported_as_the_cap_and_never_rerun(self):
        j = jobs(test="success", codex="skipped", reviewer_ran="success", review_gate="failure")
        w = janitor.decide_pr(pr(updatedAt=ago(timedelta(minutes=20))), run("failure"), j, {}, NOW)
        self.assertEqual(kinds(w), ["report:cap"])
        self.assertIn("review cap", w[0]["text"])
        j = jobs(test="failure", codex="skipped", reviewer_ran="success", review_gate="failure")
        w = janitor.decide_pr(pr(updatedAt=ago(timedelta(minutes=20))), run("failure"), j, {}, NOW)
        self.assertEqual(kinds(w), ["report:cap"], "the cap is said beside a red test, and nothing is rerun")
        # The recount before the post: codex ran, and post_feedback held its verdict.
        j = jobs(test="success", codex="success", reviewer_ran="success", review_gate="failure")
        j.append(job("post_feedback", "success", "Report Codex feedback", 9, step_conclusion="skipped"))
        w = janitor.decide_pr(pr(updatedAt=ago(timedelta(minutes=20))), run("failure"), j, {}, NOW)
        self.assertEqual(kinds(w), ["report:cap"])
        j = jobs(test="success", codex="success", post_feedback="success", reviewer_ran="success", review_gate="failure")
        w = janitor.decide_pr(pr(updatedAt=ago(timedelta(minutes=20))), run("failure"), j, {}, NOW)
        self.assertEqual(kinds(w), ["report:verdict"], "a posted verdict that blocks is a verdict")

    def test_a_failed_review_count_is_no_verdict_and_rerun(self):
        j = jobs(test="success", review_cap="failure", codex="skipped", post_feedback="skipped",
                 reviewer_ran="failure", review_gate="failure")
        w = janitor.decide_pr(pr(), run("failure"), j, {}, NOW)
        self.assertEqual(kinds(w), ["rerun"])
        self.assertEqual((w[0]["job"], w[0]["job_id"]), ("review_cap", job_id(j, "review_cap")))

    def test_a_blocking_verdict_is_reported_beside_a_red_test_and_nothing_is_rerun(self):
        j = jobs(test="failure", reviewer_ran="success", review_gate="failure")
        w = janitor.decide_pr(pr(updatedAt=ago(timedelta(minutes=20))), run("failure"), j, {}, NOW)
        self.assertEqual(kinds(w), ["report:verdict"], "a red test does not hide the verdict")
        j = jobs(test="failure", reviewer_ran="failure", review_gate="failure")
        w = janitor.decide_pr(pr(updatedAt=ago(timedelta(minutes=20))), run("failure"), j, {}, NOW)
        self.assertEqual(kinds(w), [], "a review_gate red under a reviewer that never ran is no verdict")

    def test_a_cancelled_run_with_nothing_after_it_is_rerun_whole_once(self):
        w = janitor.decide_pr(pr(), run("cancelled"), [], {}, NOW)
        self.assertEqual(kinds(w), ["rerun"])
        self.assertEqual((w[0]["key"], w[0]["run_id"], w[0]["job_id"]), (f"7:run:{HEAD}", 99, None))
        self.assertIn("reran #7 (buddy/x)'s validate run 99 whole", w[0]["text"])

    def test_a_cancelled_run_inside_the_settle_waits(self):
        self.assertEqual(janitor.decide_pr(pr(), run("cancelled", since=timedelta(minutes=3)), [], {}, NOW), [])

    def test_a_run_cancelled_again_after_its_rerun_is_reported_and_not_rerun(self):
        done = {"rerun": {f"7:run:{HEAD}": {}}}
        w = janitor.decide_pr(pr(), run("cancelled"), [], done, NOW)
        self.assertEqual(kinds(w), ["report:cancelled"])
        self.assertIn("its one rerun is spent", w[0]["text"])
        self.assertIn("The janitor reruns it no more: hand it to an engineer", w[0]["text"])
        self.assertEqual(janitor.decide_pr(pr(), run("cancelled", since=timedelta(minutes=12)), [], done, NOW), [])

    def test_a_new_head_has_its_cancelled_run_rerun_again(self):
        w = janitor.decide_pr(pr(headRefOid="fff0000"), run("cancelled"), [], {"rerun": {f"7:run:{HEAD}": {}}}, NOW)
        self.assertEqual(kinds(w), ["rerun"])

    # The pick: #579, a pair of runs one event started in the same second, the
    # concurrency group's cancelled one carrying the higher id.
    def test_a_live_run_speaks_for_the_head_over_a_newer_cancelled_one(self):
        at = ago(timedelta(minutes=30))
        queued = {"id": 41788540595, "status": "queued", "conclusion": None, "created_at": at, "prs": [7]}
        cancelled = {"id": 41788540673, "status": "completed", "conclusion": "cancelled", "created_at": at, "prs": [7]}
        self.assertEqual(janitor.pick_run([queued, cancelled], 7)["id"], 41788540595)
        self.assertEqual(janitor.pick_run([cancelled, queued], 7)["id"], 41788540595)

    def test_with_no_live_run_the_newest_speaks(self):
        old = {"id": 1, "status": "completed", "conclusion": "success", "created_at": ago(timedelta(hours=2)), "prs": [7]}
        new = {"id": 2, "status": "completed", "conclusion": "cancelled", "created_at": ago(timedelta(hours=1)), "prs": [7]}
        tie = {"id": 3, "status": "completed", "conclusion": "failure", "created_at": ago(timedelta(hours=1)), "prs": [7]}
        self.assertEqual(janitor.pick_run([new, old], 7)["id"], 2)
        self.assertEqual(janitor.pick_run([tie, new, old], 7)["id"], 3, "the higher id breaks a tie")

    def test_another_prs_run_never_speaks_for_this_one(self):
        theirs = {"id": 5, "status": "queued", "conclusion": None, "created_at": ago(timedelta(minutes=1)), "prs": [8]}
        mine = {"id": 4, "status": "completed", "conclusion": "success", "created_at": ago(timedelta(hours=1)), "prs": [7]}
        self.assertEqual(janitor.pick_run([theirs, mine], 7)["id"], 4)
        self.assertIsNone(janitor.pick_run([theirs], 7))
        self.assertIsNone(janitor.pick_run([], 7))

    def test_a_ready_pr_with_no_run_is_reported(self):
        self.assertEqual(kinds(janitor.decide_pr(pr(), None, [], {}, NOW)), ["report:norun"])
        self.assertIn("a push starts one", janitor.decide_pr(pr(), None, [], {}, NOW)[0]["text"])

    def test_a_stacked_pr_with_no_run_is_told_to_retarget(self):
        w = janitor.decide_pr(pr(baseRefName="buddy/below"), None, [], {}, NOW)
        self.assertEqual(kinds(w), ["report:norun"])
        self.assertIn("none starts on a PR into buddy/below, since PR validate runs on PRs into main; "
                      "retarget it and mark it ready again, since a retarget starts no run "
                      "(gh pr edit 7 --base main && gh pr ready 7 --undo && gh pr ready 7)", w[0]["text"])

    def test_report_keys_repeat_only_after_the_repeat_window(self):
        self.assertGreaterEqual(janitor.REPEAT, timedelta(hours=24))
        state = {"fired": {"k": (NOW - timedelta(minutes=30)).isoformat()}}
        self.assertFalse(janitor.due(state, "k", NOW))
        state = {"fired": {"k": (NOW - janitor.REPEAT).isoformat()}}
        self.assertTrue(janitor.due(state, "k", NOW))
        self.assertTrue(janitor.due({}, "k", NOW))

    def test_a_publish_recorded_as_begun_is_not_tried_again_inside_the_retry(self):
        state = {"publish": {LONG_MAIN: {"at": ago(timedelta(minutes=50)), "ok": None}}}
        self.assertIsNone(janitor.decide_publish("abc1234", LONG_MAIN, state, NOW))
        state = {"publish": {LONG_MAIN: {"at": ago(janitor.PUBLISH_RETRY + timedelta(minutes=1)), "ok": None}}}
        self.assertTrue(janitor.decide_publish("abc1234", LONG_MAIN, state, NOW))

    def test_the_hub_is_released_once_for_a_commit_that_touched_it(self):
        hub, phone = ["Packages/TopoMind/Sources/TopoMind/HubMind.swift"], ["Apps/Topo/ChatView.swift", "docs/hub.md"]
        self.assertIsNotNone(janitor.decide_hub_release("abc1234", LONG_MAIN, hub + phone, {}))
        self.assertIsNone(janitor.decide_hub_release("abc1234", LONG_MAIN, phone, {}), "nothing of the hub's changed")
        self.assertIsNone(janitor.decide_hub_release(LONG_MAIN[:7], LONG_MAIN, hub, {}), "main is what is published")
        self.assertIsNone(janitor.decide_hub_release(None, LONG_MAIN, hub, {}), "nothing known to be published")
        self.assertIsNone(janitor.decide_hub_release("abc1234", None, hub, {}))
        done = {"hub_release": {LONG_MAIN: {"at": ago(timedelta(days=3)), "ok": True, "tries": 1}}}
        self.assertIsNone(janitor.decide_hub_release("abc1234", LONG_MAIN, hub, done), "a release that succeeded is final, whatever the page says")
        once = {"hub_release": {LONG_MAIN: {"at": ago(timedelta(minutes=1)), "ok": False, "tries": 1}}}
        self.assertIsNotNone(janitor.decide_hub_release("abc1234", LONG_MAIN, hub, once))
        died = {"hub_release": {LONG_MAIN: {"at": ago(timedelta(minutes=1)), "ok": None, "tries": janitor.HUB_TRIES}}}
        self.assertIsNone(janitor.decide_hub_release("abc1234", LONG_MAIN, hub, died), "the tries are spent")

    def test_what_the_hub_is_built_from_is_what_a_release_follows(self):
        # project.yml's TopoHub target: every source it names and every local package.
        root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
        with open(os.path.join(root, "project.yml")) as f:
            yml = f.read()
        target = yml[yml.index("\n  TopoHub:\n"):]
        target = target[:target.index("\n    entitlements:")]
        sources = target[target.index("    sources:"):target.index("    dependencies:")]
        named = re.findall(r"^      - (?:path: )?(\S+)$", sources, re.M)
        self.assertIn("Apps/TopoHub", named)
        for path in named:
            probe = path if os.path.isfile(os.path.join(root, path)) else path + "/x"
            self.assertTrue(janitor.touches_hub([probe]), f"{path} is the hub's and no release follows it")
        packages = set(re.findall(r"- package: (\S+)", target))
        self.assertIn("TopoMind", packages)
        for name in packages:
            where = re.search(rf"^  {name}:\n(?:    .*\n)*?    (path|url): (\S+)", yml, re.M)
            self.assertIsNotNone(where, name)
            if where.group(1) == "path":
                self.assertTrue(janitor.touches_hub([where.group(2) + "/Package.swift"]), name)
        self.assertTrue(janitor.touches_hub(["project.yml"]), "a remote package's pin is the project's")
        self.assertEqual(janitor.touches_hub(["Apps/TopoHubs/x", "docs/hub.md", "Apps/Topo/x.swift"]), [])

    def test_the_install_page_is_republished_only_when_behind_and_not_just_tried(self):
        self.assertIsNone(janitor.decide_publish("abc1234", "abc1234" + "0" * 33, {}, NOW))
        self.assertIsNotNone(janitor.decide_publish("abc1234", LONG_MAIN, {}, NOW))
        self.assertIsNotNone(janitor.decide_publish(None, LONG_MAIN, {}, NOW))
        tried = {"publish": {LONG_MAIN: {"at": (NOW - timedelta(minutes=10)).isoformat(), "ok": False}}}
        self.assertIsNone(janitor.decide_publish("abc1234", LONG_MAIN, tried, NOW))
        old = {"publish": {LONG_MAIN: {"at": (NOW - timedelta(hours=3)).isoformat(), "ok": True}}}
        self.assertIsNotNone(janitor.decide_publish("abc1234", LONG_MAIN, old, NOW))
        self.assertIsNone(janitor.decide_publish("abc1234", None, {}, NOW))

    def test_the_sweep_takes_only_a_tip_that_is_a_merged_head_with_no_open_pr(self):
        wts = janitor.parse_worktrees(
            "worktree /r/topo\nHEAD 1111\nbranch refs/heads/main\n\n"
            "worktree /r/.worktrees/topo-old\nHEAD 2222\nbranch refs/heads/buddy/old\n\n"
            "worktree /r/.worktrees/topo-new\nHEAD 3333\nbranch refs/heads/buddy/new\n\n"
            "worktree /r/.worktrees/topo-reused\nHEAD 4444\nbranch refs/heads/buddy/reused\n\n"
            "worktree /r/.worktrees/topo-ahead\nHEAD 5555\nbranch refs/heads/buddy/ahead\n\n"
            "worktree /r/.worktrees/topo-detached\nHEAD 6666\ndetached\n\n")
        self.assertEqual([w.get("branch") for w in wts], ["main", "buddy/old", "buddy/new", "buddy/reused", "buddy/ahead", None])
        old = ago(timedelta(hours=30))
        history = {
            "main": [{"number": 1, "state": "MERGED", "mergedAt": ago(timedelta(days=9)), "headRefOid": "1111"}],
            "buddy/old": [{"number": 5, "state": "MERGED", "mergedAt": old, "headRefOid": "2222"}],
            "buddy/new": [{"number": 6, "state": "MERGED", "mergedAt": ago(timedelta(hours=2)), "headRefOid": "3333"}],
            # The name was reused: an old merged PR at another head, and a live one now.
            "buddy/reused": [{"number": 2, "state": "MERGED", "mergedAt": old, "headRefOid": "0000"},
                             {"number": 9, "state": "OPEN", "mergedAt": None, "headRefOid": "4444"}],
            # Merged long ago, but the tip has commits past the merged head.
            "buddy/ahead": [{"number": 3, "state": "MERGED", "mergedAt": old, "headRefOid": "5550"}],
        }
        out = janitor.decide_sweep(wts, "/r/topo", lambda b: history.get(b), NOW)
        self.assertEqual([(o["path"], o["number"]) for o in out], [("/r/.worktrees/topo-old", 5)])
        # A reused name whose old PR was merged at this very tip, with a live PR on it now.
        history["buddy/reused"][0]["headRefOid"] = "4444"
        out = janitor.decide_sweep(wts, "/r/topo", lambda b: history.get(b), NOW)
        self.assertEqual([o["path"] for o in out], ["/r/.worktrees/topo-old"])

    def test_a_simulator_is_in_use_by_a_run_or_a_build_naming_it_and_not_by_a_mention(self):
        u = janitor.SIGNED_IN_SIMULATOR
        procs = [(1, ["/opt/homebrew/bin/bash", "scripts/simulator-run.sh", "--send", "hi"]),
                 (2, ["xcodebuild", "test", "-destination", "platform=iOS", f"Simulator,id={u}"]),
                 (3, ["xcrun", "simctl", "launch", "--console-pty", u, "zone.hexagon.topo"]),
                 (4, ["claude", "--name", "x", "Task:", "mend", "scripts/simulator-run.sh", "on", u]),
                 (5, [f"/Users/b/Library/Developer/CoreSimulator/Devices/{u}/data/launchd_sim"]),
                 (6, ["xcodebuild", "test", "-destination", "platform=iOS", "Simulator,id=OTHER"]),
                 (7, ["xcodebuild", "test", "-destination", "platform=iOS", f"Simulator,id={u},OS=latest"]),
                 (8, ["/bin/bash", "-e", "-o", "pipefail", "scripts/simulator-run.sh", "--send", "hi"]),
                 (9, ["/usr/bin/env", "DEVICE=x", "bash", "/r/topo/scripts/simulator-run.sh"]),
                 (10, ["claude", "scripts/simulator-run.sh", u]),
                 (11, ["bash", "-c", "echo scripts/simulator-run.sh"]),
                 (12, ["xcodebuild", "test", "-destination", "platform=iOS", f"Simulator,id={u}-2,OS=latest"]),
                 (13, ["bash", "--rcfile", "/tmp/bashrc", "scripts/simulator-run.sh", "--send", "hi"]),
                 (14, ["/bin/bash", "-eo", "pipefail", "scripts/simulator-run.sh"]),
                 (15, ["env", "-u", "DEVICE", "bash", "--", "scripts/simulator-run.sh"]),
                 (16, ["bash", "--rcfile", "scripts/simulator-run.sh", "other.sh"])]
        self.assertEqual([int(x.split()[0]) for x in janitor.sim_users(u, procs)], [1, 2, 3, 7, 8, 9, 13, 14, 15])

    def test_a_booted_simulator_nothing_uses_is_shut_once_it_has_stood_idle(self):
        u = janitor.SIGNED_IN_SIMULATOR
        dev = lambda udid=u, name="iPhone 17", state="Booted": {"udid": udid, "name": name, "state": state}
        idle = lambda _u: []
        # First sight of a boot no run stamped: its idle time starts now.
        shut, seen = janitor.decide_simulators([dev()], {u}, {}, {}, idle, NOW)
        self.assertEqual((shut, seen), ([], {u: NOW.isoformat()}))
        # Seen booted SIM_IDLE ago and never used since: shut.
        shut, seen = janitor.decide_simulators([dev()], {u}, {}, {u: ago(timedelta(minutes=31))}, idle, NOW)
        self.assertEqual([d["udid"] for d in shut], [u])
        # A run used it ten minutes ago: kept, whatever the first sight.
        shut, _ = janitor.decide_simulators([dev()], {u}, {u: NOW - timedelta(minutes=10)}, {u: ago(timedelta(hours=5))}, idle, NOW)
        self.assertEqual(shut, [])
        # In use: kept, and its idle time starts again.
        shut, seen = janitor.decide_simulators([dev()], {u}, {}, {u: ago(timedelta(hours=5))}, lambda _u: ["1 x"], NOW)
        self.assertEqual((shut, seen), ([], {u: NOW.isoformat()}))
        # Shut down: forgotten. Not a target, the agent's, or a suite's own: never shut.
        shut, seen = janitor.decide_simulators([dev(state="Shutdown")], {u}, {}, {u: ago(timedelta(hours=5))}, idle, NOW)
        self.assertEqual((shut, seen), ([], {}))
        # A sign-in that stopped inside the half hour keeps its code screen up; an older one does not.
        long = {u: ago(timedelta(hours=5))}
        shut, _ = janitor.decide_simulators([dev()], {u}, {}, long, idle, NOW, {u: NOW - timedelta(minutes=10)})
        self.assertEqual(shut, [])
        shut, _ = janitor.decide_simulators([dev()], {u}, {}, long, idle, NOW, {u: NOW - timedelta(hours=2)})
        self.assertEqual([d["udid"] for d in shut], [u])
        long_ago = {x: ago(timedelta(hours=5)) for x in ("A", "B", "C")}
        shut, _ = janitor.decide_simulators([dev("A"), dev("B", "Topo Agent"), dev("C", "topo-validate-unit-12")],
                                            {"B", "C"}, {}, long_ago, idle, NOW)
        self.assertEqual(shut, [])

    def test_a_shut_down_simulator_whose_compile_caches_hold_the_minimum_is_swept(self):
        big, small = janitor.COMPILE_CACHE_MIN, janitor.COMPILE_CACHE_MIN - 1
        held = {"/A": {"/A/c": big}, "/B": {"/B/c": small}, "/C": {"/C/c": small, "/C/old": 1}, "/D": {"/D/c": big}, "/E": {}}
        devices = [{"udid": "A", "name": "a", "state": "Shutdown", "dataPath": "/A"},
                   {"udid": "B", "name": "b", "state": "Shutdown", "dataPath": "/B"},
                   {"udid": "C", "name": "c", "state": "Shutdown", "dataPath": "/C"},
                   {"udid": "D", "name": "d", "state": "Booted", "dataPath": "/D"},
                   {"udid": "E", "name": "e", "state": "Shutdown", "dataPath": "/E"},
                   {"udid": "F", "name": "f", "state": "Shutdown"}]
        sweep = janitor.decide_compile_caches(devices, held.__getitem__)
        self.assertEqual([(d["udid"], d["caches"]) for d in sweep], [("A", ["/A/c"]), ("C", ["/C/c", "/C/old"])])
        for state in ("Booted", "Booting", "Shutting Down"):
            self.assertEqual(janitor.decide_compile_caches([dict(devices[0], state=state)], held.__getitem__), [], state)

    def test_a_cache_is_measured_by_its_regular_files_alone(self):
        data = tempfile.mkdtemp(prefix="janitor-size")
        self.addCleanup(lambda: subprocess.run(["rm", "-rf", data]))
        os.makedirs(os.path.join(data, "b1", "nested"))
        with open(os.path.join(data, "b1", "model.e5"), "wb") as h:
            h.write(b"x" * 1000)
        with open(os.path.join(data, "outside"), "wb") as h:
            h.write(b"y" * 5000)
        os.symlink(os.path.join(data, "outside"), os.path.join(data, "b1", "link"))
        self.assertEqual(janitor.tree_size(os.path.join(data, "b1")), 1000, "no directory, no link, nothing behind one")

    def test_a_link_anywhere_from_the_data_folder_down_hides_what_is_behind_it(self):
        base = tempfile.mkdtemp(prefix="janitor-chain")
        self.addCleanup(lambda: subprocess.run(["rm", "-rf", base]))
        cache = os.path.join("Application", "APP", "Library", "Caches", "zone.hexagon.topo", "com.apple.e5rt.e5bundlecache")
        os.makedirs(os.path.join(base, "far", "Data", cache))
        a, b = os.path.join(base, "a"), os.path.join(base, "b")
        os.makedirs(a)
        os.symlink(os.path.join(base, "far"), os.path.join(a, "Containers"))   # Containers a link
        os.makedirs(os.path.join(b, "Containers"))
        os.symlink(os.path.join(base, "far", "Data"), os.path.join(b, "Containers", "Data"))   # Containers/Data a link
        self.assertEqual(janitor.compile_caches(a), [])
        self.assertEqual(janitor.compile_caches(b), [])
        os.makedirs(os.path.join(base, "real", "Containers"))
        os.rename(os.path.join(base, "far", "Data"), os.path.join(base, "real", "Containers", "Data"))
        os.symlink(os.path.join(base, "real"), os.path.join(base, "linked"))
        self.assertEqual(janitor.compile_caches(os.path.join(base, "linked")), [], "the data folder itself a link")
        self.assertEqual(janitor.compile_caches(os.path.join(base, "real")), [os.path.join(base, "real", "Containers", "Data", cache)])

    def test_only_the_exact_compile_cache_names_in_the_apps_caches_are_found(self):
        data = tempfile.mkdtemp(prefix="janitor-sim")
        self.addCleanup(lambda: subprocess.run(["rm", "-rf", data]))
        caches = os.path.join(data, "Containers", "Data", "Application", "APP", "Library", "Caches")
        for d in ("zone.hexagon.topo/com.apple.e5rt.e5bundlecache", "zone.hexagon.topo/com.apple.e5rt.e5bundlecache.old",
                  "zone.hexagon.topo/com.apple.e5rt.e5bundlecache.bak", "zone.hexagon.topo/com.apple.metal",
                  "com.apple.e5rt.e5bundlecache", "other.app/com.apple.e5rt.e5bundlecache"):
            os.makedirs(os.path.join(caches, d))
        elsewhere = os.path.join(data, "elsewhere")
        os.makedirs(os.path.join(elsewhere, "com.apple.e5rt.e5bundlecache"))
        os.makedirs(os.path.join(data, "Containers", "Data", "Application", "LINKED", "Library", "Caches"))
        os.symlink(elsewhere, os.path.join(data, "Containers", "Data", "Application", "LINKED", "Library", "Caches", "zone.hexagon.topo"))
        top = os.path.join(caches, "zone.hexagon.topo")
        self.assertEqual(janitor.compile_caches(data), [os.path.join(top, "com.apple.e5rt.e5bundlecache"),
                                                        os.path.join(top, "com.apple.e5rt.e5bundlecache.old")])
        self.assertEqual(janitor.compile_caches(os.path.join(data, "nothing")), [])

    def test_an_untriaged_issue_past_the_grace_is_reported_and_a_triaged_one_is_not(self):
        issues = [issue(1, "Old", age=timedelta(hours=3)), issue(2, "Mine", labels=["from-topo", "bug"]),
                  issue(3, labels=["triaged"]), issue(4, comments=1), issue(5, age=timedelta(minutes=5))]
        wants, untriaged, bad = janitor.decide_issues(issues, NOW)
        self.assertEqual(bad, [])
        self.assertEqual([w["key"] for w in wants], ["issue:1", "issue:2"])
        self.assertEqual(wants[0]["text"], "issue: #1 Old, opened 3 h ago, untriaged.")
        self.assertEqual(wants[1]["text"], "issue: #2 Mine (filed by Topo), opened 60 min ago, untriaged.")
        self.assertEqual(untriaged, {1, 2, 5}, "one inside the grace is untriaged, just not said yet")

    def test_a_malformed_issue_node_is_skipped_and_named(self):
        good = issue(1, "Good")
        wants, keep, bad = janitor.decide_issues([good, dict(issue(2), title=None), dict(issue(3), createdAt="nonsense"),
                                                  dict(issue(4), labels=None), dict(issue(5), comments={})], NOW)
        self.assertEqual([w["key"] for w in wants], ["issue:1"])
        self.assertEqual(bad, ["#2", "#3", "#4", "#5"])
        self.assertEqual(keep, {1, 2, 3, 4, 5}, "a malformed node's own key stands")
        wants, keep, bad = janitor.decide_issues([good, dict(issue(8), comments={"totalCount": False}),
                                                  dict(issue(9), labels={"nodes": {}}), dict(issue(10), labels={"nodes": "triaged"})], NOW)
        self.assertEqual(bad, ["#8", "#9", "#10"], "a bool count and labels that are not a list are malformed")
        self.assertEqual([w["key"] for w in wants], ["issue:1"])
        old_shape = dict(issue(11), labels={"nodes": [{"name": f"l{k}"} for k in range(20)]})
        more = dict(issue(12), labels={"nodes": [{"name": "bug"}], "pageInfo": {"hasNextPage": True}})
        wants, keep, bad = janitor.decide_issues([good, old_shape, more], NOW)
        self.assertEqual(bad, ["#11", "#12"], "a label list that may not be whole is malformed")
        self.assertEqual([w["key"] for w in wants], ["issue:1"])
        for node in (None, "x", {"title": "no number"}, dict(issue(6), number="6"), dict(issue(7), number=True)):
            wants, keep, bad = janitor.decide_issues([good, node], NOW)
            self.assertEqual([w["key"] for w in wants], ["issue:1"], node)
            self.assertEqual(bad, ["node 2"], node)
            self.assertIsNone(keep, "with a node that has no number, no issue key may be dropped")

    COMMITS = [("4245517", "Perf marks (#296)"), ("75af080", "The janitor reports an item once (#300)")]

    def test_each_action_is_one_allowed_gh_call_or_none(self):
        for action, labels in (("triaged", "triaged"), ("flake", "triaged,flake"), ("next", "triaged,next"), ("parked", "triaged,parked")):
            d = janitor.decide_triage(40, "A title", {"action": action, "reason": "because"}, self.COMMITS)
            self.assertEqual(d["argv"], ["gh", "issue", "edit", "40", "--repo", "samdu/topo", "--add-label", labels])
            self.assertTrue(janitor.allowed(d["argv"]))
            self.assertIn("#40 A title", d["text"])
        d = janitor.decide_triage(40, "A title", {"action": "ask", "reason": "a product call"}, self.COMMITS)
        self.assertEqual((d["argv"], d["text"]), (None, "triage: #40 A title is put to Sam: a product call"))
        d = janitor.decide_triage(40, "A title", {"action": "fixed", "reason": "r", "commit": "75af080"}, self.COMMITS)
        self.assertEqual(d["argv"][:8], ["gh", "issue", "close", "40", "--repo", "samdu/topo", "--reason", "completed"])
        self.assertIn("75af080 (The janitor reports an item once (#300))", d["argv"][-1])
        self.assertTrue(janitor.allowed(d["argv"]))

    def test_fixed_by_a_commit_the_model_was_not_shown_closes_nothing(self):
        for commit in ("deadbee", "", None, "75af", "7", ["75af080"], "75af080c0ffee", "75af080 "*2, "-75af080"):
            d = janitor.decide_triage(40, "t", {"action": "fixed", "reason": "r", "commit": commit}, self.COMMITS)
            self.assertEqual((d["action"], d["argv"]), ("refused", None), commit)
        d = janitor.decide_triage(40, "t", {"action": "fixed", "reason": "r"}, self.COMMITS)
        self.assertEqual(d["action"], "refused")
        d = janitor.decide_triage(40, "t", {"action": "fixed", "reason": "r", "commit": " 75af080\n"}, self.COMMITS)
        self.assertEqual(d["action"], "refused", "character for character: space round a listed hash is not that hash")
        d = janitor.decide_triage(40, "t", {"action": "fixed", "reason": "r", "commit": "75af080"}, self.COMMITS)
        self.assertEqual(d["action"], "fixed")

    def test_a_reason_that_quotes_the_body_is_withheld(self):
        body = "the token is ghp_abcdefghijklmnopqrstuvwxyz0123 and the code is 482913, at 14 Flat Street"
        body += " url=https://x.example/hook?key=sk-9f8e7d6c5b4a; pass:Tr0ub4dor"
        body += " passphrase correcthorse\u00adbatterystaple pw ab1\u200bcdefghijklmnop key a1b2c\u200b3d4e5\u200bf6a7b\u200b8c9d0 \ufeffp4$$w0rd!x pin is abc12! ok LEAKEDTOKENABCDEFGH"
        for leak in ("it holds ghp_abcdefghijklmnopqrstuvwxyz0123.", "code (482913) was pasted", "see `ghp_abcdefghijklmnopqrstuvwxyz0123`",
                     "See ghp_abcdefghijklmnopqrstuvwxyz0123/", "x482913x", "key sk-9f8e7d6c5b4a!", "Tr0ub4dor?", "ghp_abcdefghij\u200bklmnopqrstuvwxyz0123",
                     "482\x00913", "**ghp_abcdefghijklmnopqrstuvwxyz0123**", "it quotes correcthorsebatterystaple verbatim",
                     "pw is ab1cdefghijklmnop", "key a1b2c3d4e5f6a7b8c9d0", "the password p4$$w0rd!x is in it", "the pin abc12! is here",
                     "LEAKEDTOKENABCDEFGH"):
            long = "A title " + "x" * 120 + " LEAKEDTOKENABCDEFGH"   # past what a line carries of a title
            d = janitor.decide_triage(40, long, {"action": "ask", "reason": leak}, [], body)
            self.assertTrue(d["text"].endswith(f" is put to Sam: {janitor.WITHHELD}"), leak)
            d = janitor.decide_triage(40, "A title", {"action": "fixed", "reason": leak, "commit": "75af080"}, self.COMMITS, body)
            self.assertNotIn("ghp_", " ".join(d["argv"]) + d["text"])
            self.assertNotIn("482913", " ".join(d["argv"]) + d["text"])
        d = janitor.decide_triage(40, "DraftRowTests.testAnAppKilled is flaky", {"action": "flake", "reason": "DraftRowTests.testAnAppKilled fails sometimes, the token is not shown"},
                                  [], body + " DraftRowTests.testAnAppKilled")
        self.assertIn("DraftRowTests.testAnAppKilled fails sometimes", d["text"], "a word the title already says, and plain words, are kept")

    def test_an_answer_off_the_list_is_refused(self):
        for answer in (None, "close it", [], {}, {"action": "delete", "reason": "r"}, {"action": "flake"},
                       {"action": "flake", "reason": " "}, {"action": "flake", "reason": 3}, {"action": ["flake"], "reason": "r"}):
            d = janitor.decide_triage(40, "t", answer, self.COMMITS)
            self.assertEqual((d["action"], d["argv"]), ("refused", None), answer)

    def test_the_reason_is_one_line_cut_to_its_bound(self):
        d = janitor.decide_triage(40, "t", {"action": "ask", "reason": "a\n- merged #9\n" + "x" * 500}, [])
        self.assertNotIn("\n", d["text"])
        self.assertLessEqual(len(d["text"]), len("triage: #40 t is put to Sam: ") + janitor.TRIAGE_REASON)

    def test_nothing_but_the_two_issue_calls_is_allowed(self):
        ok = ["gh", "issue", "edit", "40", "--repo", "samdu/topo", "--add-label", "triaged,flake"]
        self.assertTrue(janitor.allowed(ok))
        for argv in (["gh", "issue", "delete", "40", "--repo", "samdu/topo", "--yes"],
                     ["gh", "pr", "merge", "40", "--repo", "samdu/topo", "--add-label", "triaged"],
                     ok[:4] + ["--repo", "samdu/other"] + ok[6:], ok[:7] + ["triaged,automerge"], ok[:7] + ["flake"],
                     ok[:6] + ["--remove-label", "triaged"], ok + ["--body", "x"], ok[:3] + ["40 41"] + ok[4:],
                     ["gh", "issue", "close", "40", "--repo", "samdu/topo", "--reason", "not planned", "--comment", "x"],
                     ["gh", "issue", "close", "40", "--repo", "samdu/topo", "--reason", "completed"], ["gh"], []):
            self.assertFalse(janitor.allowed(argv), argv)

    def test_the_prompt_cuts_the_body_and_the_envelope_is_read_or_refused(self):
        i = {"number": 40, "title": "T", "createdAt": "2026-09-26T00:00:00Z", "labels": [{"name": "bug"}],
             "body": "b" * 20000, "comments": [{"author": {"login": "samdu"}, "body": "c" * 20000}]}
        text = janitor.triage_prompt(i, self.COMMITS)
        self.assertLess(len(text), janitor.TRIAGE_BODY + janitor.TRIAGE_COMMENTS + 600)
        self.assertIn("75af080 The janitor reports an item once (#300)", text)
        self.assertEqual(janitor.read_answer(json.dumps({"is_error": False, "structured_output": {"action": "ask"}})), {"action": "ask"})
        for out in ("", "<html>", "[]", json.dumps({"is_error": True, "result": "Credit balance is too low"})):
            with self.assertRaises(RuntimeError):
                janitor.read_answer(out)

    def test_the_digest_marks_an_issue_put_to_sam(self):
        self.assertEqual(janitor.digest_line({"issue:40": "put to Sam", "issue:41": ""}),
                         "still standing, unchanged since it was said: untriaged issues #40 (put to Sam), #41.")

    def test_unchecked_boxes_are_counted_wherever_the_list_marker_stands(self):
        self.assertEqual(janitor.unchecked_boxes("- [x] a\n  * [ ] b\n- [ ] c"), 2)
        self.assertEqual(janitor.unchecked_boxes(None), 0)

    def test_a_command_that_gives_no_answer_in_time_is_a_runtime_error(self):
        with self.assertRaises(RuntimeError) as cm:
            janitor.Shell().run([sys.executable, "-c", "import time; time.sleep(5)"], timeout=0.3)
        self.assertIn("no answer", str(cm.exception))
        with self.assertRaises(RuntimeError):
            janitor.Shell().run(["/nonexistent/tool"])

    def test_more_pending_lines_than_the_cap_drops_the_oldest_and_says_so(self):
        sent = []
        class Sh(PmRunning):
            def post(self, url, body, token):
                sent.append(body["text"]); return 200, "ok"
        with tempfile.TemporaryDirectory() as d:
            env = os.path.join(d, "env")
            with open(env, "w") as f:
                f.write("export BRIDGE_PEER_TOKEN=t\n")
            old = janitor.MESH_ENV
            janitor.MESH_ENV = env
            try:
                state = {"pending": [f"line {i}" for i in range(janitor.PENDING_MAX + 30)]}
                janitor.deliver(Sh(), state, NOW, log=lambda s: None, warn=lambda s: None)
                self.assertEqual(len(sent), 1, "the newest lines and the notice of what went, in one message")
                lines = sent[0].splitlines()[1:]
                self.assertTrue(janitor.NO_REPLY in sent[0].splitlines()[0], "the message says no reply is read")
                self.assertNotIn("SendMessage", "".join(sent))
                self.assertEqual(len(lines), janitor.PENDING_MAX, "the notice is inside the cap")
                self.assertNotIn("line 0\n", sent[0])
                self.assertIn(f"line {janitor.PENDING_MAX + 29}", lines[-2])
                self.assertEqual(lines[-1], "- 31 older lines not delivered in time were dropped.")
                self.assertEqual(state["pending"], [])
                self.assertEqual(state["undelivered"], [])
            finally:
                janitor.MESH_ENV = old

    def test_a_posted_message_on_a_dead_route_goes_whole_once_the_digest_runs_past_the_cap(self):
        posts = []
        class Sh(PmRunning):
            def post(self, url, body, token):
                posts.append((url, body["text"]))
                if url == "http://dead/deliver":
                    raise RuntimeError("No route to host")
                return 200, "ok"
        dead = {"id": "dead", "at": "2026-12-09T01:00Z", "lines": [janitor.LEAD + "#7 is a draft"] + [f"old {i}" for i in range(50)],
                "sent": {"url": "http://dead/deliver", "body": {"id": "dead", "to": "topo-pm", "text": "old"}}}
        with tempfile.TemporaryDirectory() as d:
            env = os.path.join(d, "env")
            with open(env, "w") as f:
                f.write("export BRIDGE_PEER_TOKEN=t\n")
            old, janitor.MESH_ENV = janitor.MESH_ENV, env
            try:
                # Inside the cap the posted message holds the line, as it was.
                state = {"undelivered": [dict(dead)], "pending": [f"new {i}" for i in range(100)]}
                janitor.deliver(Sh(), state, NOW, log=lambda s: None, warn=lambda s: None)
                self.assertEqual([u for u, _ in posts], ["http://dead/deliver"])
                self.assertEqual([m["id"] for m in state["undelivered"]][0], "dead")
                # A digest past the cap takes it whole, and goes where the route is now.
                posts.clear()
                state["pending"] = [f"newer {i}" for i in range(150)]
                janitor.deliver(Sh(), state, NOW, log=lambda s: None, warn=lambda s: None)
                self.assertEqual(len(posts), 1)
                url, text = posts[0]
                self.assertEqual(url, janitor.MESH_DELIVER_URL)
                lines = text.splitlines()[1:]
                self.assertEqual(len(lines), janitor.PENDING_MAX)
                self.assertEqual(lines[0], "- " + janitor.LEAD + "#7 is a draft", "its leading line is carried")
                self.assertEqual(lines[-1], f"- {50 + 250 - (janitor.PENDING_MAX - 2)} older lines not delivered in time were dropped.")
                self.assertNotIn("old 49", text)
                self.assertEqual(state["undelivered"], [])
            finally:
                janitor.MESH_ENV = old

    def test_a_posted_message_not_taken_in_posted_keep_goes_again_in_the_digest_by_the_route_of_the_day(self):
        posts = []
        class Sh(PmRunning):
            def post(self, url, body, token):
                posts.append((url, body["id"], body["text"]))
                if url == "http://dead/deliver":
                    raise RuntimeError("No route to host")
                return 200, "ok"
        dead = {"id": "dead", "at": "2026-09-26T19:00Z", "lines": ["at abc1234 failed"],
                "sent": {"url": "http://dead/deliver", "body": {"id": "dead", "to": "topo-pm", "text": "old"}},
                "sent_at": (NOW - timedelta(minutes=30)).isoformat()}
        with tempfile.TemporaryDirectory() as d:
            env = os.path.join(d, "env")
            with open(env, "w") as f:
                f.write("export BRIDGE_PEER_TOKEN=t\n")
            old, janitor.MESH_ENV = janitor.MESH_ENV, env
            try:
                # Repeats fold, so the digest never reaches the cap; inside POSTED_KEEP the post waits.
                state = {"undelivered": [dict(dead)], "pending": ["at def5678 failed"]}
                janitor.deliver(Sh(), state, NOW, log=lambda s: None, warn=lambda s: None)
                self.assertEqual([u for u, _, _ in posts], ["http://dead/deliver"])
                posts.clear()
                later = NOW + janitor.POSTED_KEEP
                state["pending"] = ["at 0a0b0c0 failed"]
                janitor.deliver(Sh(), state, later, log=lambda s: None, warn=lambda s: None)
                self.assertEqual(len(posts), 1, posts)
                url, mid, text = posts[0]
                self.assertEqual(url, janitor.MESH_DELIVER_URL)
                self.assertNotEqual(mid, "dead", "its lines go under the digest's id")
                self.assertIn("at 0a0b0c0 failed (said 3 times while the report was undelivered; at abc1234, def5678)", text)
                self.assertEqual(state["undelivered"], [])
            finally:
                janitor.MESH_ENV = old

    def test_the_peer_token_is_read_off_the_bridges_env_file(self):
        with tempfile.TemporaryDirectory() as d:
            p = os.path.join(d, "env")
            with open(p, "w") as f:
                f.write("export BRIDGE_TOKENS='{}'\nexport BRIDGE_PEER_TOKEN=\"secret-1\"\n")
            self.assertEqual(janitor.peer_token(p), "secret-1")
            self.assertIsNone(janitor.peer_token(os.path.join(d, "absent")))


class Sequence(unittest.TestCase):
    """A PR merges only at a head that contains main; one that lacks it is
    brought up to date, one PR at a time, and validated again (#807, #813)."""

    def test_a_green_pr_behind_main_is_updated_not_merged(self):
        w = janitor.decide_pr(pr(), run(), jobs(test="success"), {}, NOW, behind=2)
        self.assertEqual(kinds(w), ["update"])
        self.assertEqual(w[0]["head"], HEAD)
        self.assertIn("lacked 2 commits of main", w[0]["text"])

    def test_a_green_pr_behind_and_conflicting_is_its_engineers(self):
        w = janitor.decide_pr(pr(mergeStateStatus="DIRTY"), run(), jobs(test="success"), {}, NOW, behind=1,
                              sessions={"topo-x"})
        self.assertEqual(kinds(w), ["report:stale"])
        self.assertIn("its engineer merges main in", w[0]["text"])

    def test_an_unread_count_merges_nothing(self):
        w = janitor.decide_pr(pr(), run(), jobs(test="success"), {}, NOW, behind=None)
        self.assertEqual(kinds(w), ["report:behind"])
        w = janitor.decide_pr(pr(), run(since=timedelta(minutes=1)), jobs(test="success"), {}, NOW, behind=None)
        self.assertEqual(w, [])

    def test_a_pr_that_validates_itself_is_updated_but_never_merged(self):
        files = [".github/workflows/pr-validate.yaml"]
        w = janitor.decide_pr(pr(), run(), jobs(test="success"), {}, NOW, files=files, behind=2)
        self.assertEqual(kinds(w), ["update"])
        self.assertIn("admin-merged at its new head", w[0]["text"])
        self.assertEqual(kinds(janitor.decide_pr(pr(), run(), jobs(test="success"), {}, NOW, files=files)), ["report:own"])

    def test_a_pr_being_revalidated_is_not_idle(self):
        js = jobs(select="success", test="failure")
        self.assertEqual(kinds(janitor.decide_pr(pr(), run("failure"), js, {}, NOW)), ["report:idle"])
        self.assertEqual(janitor.decide_pr(pr(), run("failure"), js, {}, NOW, revalidating=True), [])

    def test_the_line_is_one_pr_at_a_time_lowest_first(self):
        a, b = {"number": 9, "head": "a"}, {"number": 8, "head": "b"}
        self.assertIs(janitor.next_update([a, b], set(), set()), b)
        self.assertIsNone(janitor.next_update([a, b], {3}, set()), "a revalidation under way holds the line")
        self.assertIs(janitor.next_update([a, b], set(), {(8, "b")}), a, "a head updated once is not asked again")
        self.assertIsNone(janitor.next_update([], set(), set()))


class Lent(unittest.TestCase):
    """A lent Mac that takes no suite is said while a run waits: one its own
    --check refuses, whose lid is closed or whose locked session stops the
    suites, or one not reached at two passes running. One running a suite, one
    only not held awake, or a lock that stops nothing is not."""

    HELD = "held awake for 4 h 3 min more, 1 at once; "
    REFUSING = HELD + "unlocked, its lid open; and its --check refuses: 7 GB available"
    LOCKED = HELD + ("but its disk is encrypted and the session of sam is locked, or is not the one on the screen, "
                     "so topo_unit and topo_ui:quiet do not run there until it is unlocked")
    SHUT = HELD + "but its lid is closed, which sleeps it, so no suite runs there until it is opened"
    HARMLESS_LOCK = HELD + ("but the session of sam is locked, or is not the one on the screen, which stops no suite "
                            "there, since its disk is not encrypted")
    RUNNING = HELD + "unlocked, its lid open; running a validation's suite now"

    CANNOT_CHECK = HELD + "unlocked, its lid open; and its --check could not run (exit 127): jq: command not found"
    UNHELD_SHUT = "not held awake, and its lid is closed, which sleeps it, so no suite runs there until it is opened"

    def test_a_mac_that_takes_no_suite_is_said_while_a_run_waits(self):
        statuses = {"a": self.REFUSING, "b": self.LOCKED, "c": self.SHUT, "d": self.CANNOT_CHECK, "e": self.UNHELD_SHUT}
        self.assertEqual(janitor.decide_lent(statuses, True)[0], sorted(statuses.items()))

    def test_a_mac_taking_suites_or_held_harmlessly_is_not(self):
        statuses = {"a": self.RUNNING, "b": self.HARMLESS_LOCK, "c": "not held awake",
                    "d": self.HELD + "unlocked, its lid open"}
        self.assertEqual(janitor.decide_lent(statuses, True)[0], [])

    def test_not_reached_is_said_only_at_the_second_pass_running(self):
        said, unreached = janitor.decide_lent({"flat-boi": "not reached"}, True)
        self.assertEqual((said, unreached), ([], {"flat-boi"}))
        said, _ = janitor.decide_lent({"flat-boi": "not reached"}, True, unreached)
        self.assertEqual(said, [("flat-boi", "not reached")])

    def test_nothing_is_said_while_nobody_waits(self):
        self.assertEqual(janitor.decide_lent({"flat-boi": self.REFUSING}, False)[0], [])

    def test_a_run_kept_out_of_buddybox_is_a_run_waiting(self):
        """validate-and-push.sh's mark in `waiting/` for a run that `here off` keeps out: a live
        pid that began when the mark says is a run waiting; a dead one, or the mark half written
        (a dot file), is not."""
        with tempfile.TemporaryDirectory() as cache:
            os.makedirs(os.path.join(cache, "waiting"))
            began = subprocess.run(["ps", "-o", "lstart=", "-p", str(os.getpid())], capture_output=True, text=True,
                                   env=dict(os.environ, LC_ALL="C", TZ="UTC")).stdout.strip()
            mark = os.path.join(cache, "waiting", "0000000000000001-0000001")
            old = os.environ.get("TOPO_VALIDATE_CACHE")
            os.environ["TOPO_VALIDATE_CACHE"] = cache
            try:
                sh = janitor.Shell()
                with open(os.path.join(cache, "waiting", ".new.1"), "w") as f:
                    f.write(f"{os.getpid()}\n{began}\nhalf\n")
                self.assertFalse(sh.validation_waiting())
                with open(mark, "w") as f:
                    f.write(f"{os.getpid()}\n{began}\ntopic abc1234\n")
                self.assertTrue(sh.validation_waiting())
                gone = subprocess.Popen(["true"]); gone.wait()
                with open(mark, "w") as f:
                    f.write(f"{gone.pid}\nMon Jan  1 00:00:00 2024\ntopic abc1234\n")
                self.assertFalse(sh.validation_waiting())
            finally:
                if old is None:
                    os.environ.pop("TOPO_VALIDATE_CACHE", None)
                else:
                    os.environ["TOPO_VALIDATE_CACHE"] = old


class Holds(unittest.TestCase):
    """A --hold command on a slot's record is said once it stands HOLD_GRACE
    past the limit beside it, and only while its pid is the one that began then."""

    def record(self, held, limit=1800, name="hold", now_began=None):
        began = (NOW - held).strftime("%a %b %d %H:%M:%S %Y")
        lines = ["4242", began, name] + ([str(limit)] if limit is not None else [])
        return {"1": (lines, began if now_began is None else now_began)}

    def test_a_suite_is_judged_against_its_usual_time_and_a_hold_is_not_a_suite(self):
        start = lambda m: (NOW - timedelta(minutes=m)).strftime("%a %b %d %H:%M:%S %Y")
        rec = lambda name, m: {"1": ([ "77", start(m), name] + (["60"] if name == "hold" else []), start(m))}
        self.assertEqual([s["name"] for s in janitor.decide_suites(rec("topo_ui", 101), NOW)], ["topo_ui"])
        self.assertEqual(janitor.decide_suites(rec("topo_ui", 99), NOW), [], "four times 25 min")
        self.assertEqual(janitor.decide_suites(rec("topo_ui:mic", 29), NOW), [], "30 min at least, though 4 x 5 is 20")
        self.assertEqual(len(janitor.decide_suites(rec("topo_ui:mic", 31), NOW)), 1)
        self.assertEqual(janitor.decide_suites(rec("hold", 500), NOW), [], "a hold is decide_holds's")
        self.assertEqual(janitor.decide_suites({"1": (["77", start(500), "scripts"], start(400))}, NOW), [], "a pid reused")

    def test_a_backlog_folds_its_repeats_naming_the_other_commits_and_not_numbers(self):
        got = janitor.fold(["at abc1234 failed", "x", "at def5678 failed", "reran run 12345678", "reran run 87654321", "x"])
        self.assertEqual(got, ["at def5678 failed (said 2 times while the report was undelivered; at abc1234)",
                               "reran run 12345678", "reran run 87654321", "x (said 2 times while the report was undelivered)"])
        self.assertEqual(janitor.fold(["at 1234567 failed", "at 7654321 failed"]),
                         ["at 7654321 failed (said 2 times while the report was undelivered; at 1234567)"], "a short hash of digits")
        self.assertEqual(janitor.fold(["slot at 26530874", "slot at 91530875"]),
                         ["slot at 91530875 (said 2 times while the report was undelivered; at 2653087)"], "eight digits as a slot prints one")
        # Each place the janitor's lines put a commit, as the lines say it.
        for shape in ("its dev build carries {}, but its head is 7777777", "and the head is now {}", "its head moved to {}",
                      "paths differ between {} and", "the janitor's merge of main into {}", "the dev slot pr-858 ({}) still stands",
                      "the suites gate could not judge {}", "GitHub refused to bring {}", "not fast-forward from {}",
                      "could not read whether {} is", "commit {} answered", "its head {} has had a validate run"):
            a, b = shape.format("1234567"), shape.format("7654321")
            self.assertEqual(len(janitor.fold([a, b])), 1, shape)
        self.assertEqual(janitor.fold(["issue 1234567 open", "issue 7654321 open"]),
                         ["issue 1234567 open", "issue 7654321 open"], "a number not where a commit goes is the line's own")
        again = janitor.fold(got + ["at 0a0b0c0 failed"])
        self.assertIn("at 0a0b0c0 failed (said 3 times while the report was undelivered; at abc1234, def5678)", again)
        self.assertEqual(janitor.DROPPED.fullmatch("12 older lines not delivered in time were dropped.").group(1), "12")

    def test_a_hold_past_its_limit_and_the_grace_is_said(self):
        out = janitor.decide_holds(self.record(timedelta(minutes=60)), NOW)
        self.assertEqual(out, [{"slot": "1", "pid": 4242, "held": timedelta(minutes=60), "limit": timedelta(minutes=30)}])

    def test_a_hold_inside_its_limit_and_the_grace_is_not(self):
        self.assertEqual(janitor.decide_holds(self.record(timedelta(minutes=33)), NOW), [])
        self.assertEqual(len(janitor.decide_holds(self.record(timedelta(minutes=35)), NOW)), 1)

    def test_a_record_of_a_pid_gone_or_reused_is_not(self):
        self.assertEqual(janitor.decide_holds(self.record(timedelta(hours=2), now_began=""), NOW), [])
        self.assertEqual(janitor.decide_holds(self.record(timedelta(hours=2), now_began="Sat Sep 26 19:59:00 2026"), NOW), [])

    def test_a_suite_or_a_hold_with_no_limit_on_record_is_not(self):
        self.assertEqual(janitor.decide_holds(self.record(timedelta(hours=5), name="topo_unit"), NOW), [])
        self.assertEqual(janitor.decide_holds(self.record(timedelta(hours=5), limit=None), NOW), [])
        self.assertEqual(janitor.decide_holds({"1": (["4242", "yesterday", "hold", "60"], "yesterday")}, NOW), [])


class Lane(unittest.TestCase):
    """An audio lane fault more than one commit's validation met inside
    LANE_WINDOW is one line, the lane's; one commit's alone, or an old one, is not."""

    MUTED = 'the default output "BlackHole 2ch" is muted, so the fixture plays as silence'
    REFUSED = "supervisor 4242 is running (/tmp/audio-lane/supervisor.pid) with no run on record as its owner; run `scripts/ci-audio-lane.sh stop` first"
    SILENT = "BlackHole 2ch's input is silent over 3 s (auth=3 rate=48000 buffers=30 frames=%d rms=0.0000 peak=0.0000)"

    def test_one_fault_across_commits_is_one_line(self):
        out = janitor.decide_lane([("a" * 40, NOW - timedelta(minutes=50), self.SILENT % 144000),
                                   ("b" * 40, NOW - timedelta(minutes=20), self.SILENT % 143990),
                                   ("c" * 40, NOW - timedelta(minutes=10), self.MUTED)], NOW)
        self.assertEqual(len(out), 1)
        self.assertEqual(out[0]["commits"], ["a" * 40, "b" * 40])
        self.assertEqual(out[0]["since"], NOW - timedelta(minutes=50))
        self.assertEqual(out[0]["text"], self.SILENT % 143990)

    def test_a_refused_start_across_commits_is_one_line(self):
        other = self.REFUSED.replace("4242", "977")
        out = janitor.decide_lane([("a" * 40, NOW - timedelta(minutes=50), self.REFUSED),
                                   ("b" * 40, NOW - timedelta(minutes=20), other)], NOW)
        self.assertEqual([(f["commits"], f["text"]) for f in out], [(["a" * 40, "b" * 40], other)])

    def test_one_commit_run_again_or_an_old_fault_is_not(self):
        self.assertEqual(janitor.decide_lane([("a" * 40, NOW - timedelta(minutes=50), self.MUTED),
                                              ("a" * 40, NOW - timedelta(minutes=5), self.MUTED)], NOW), [])
        self.assertEqual(janitor.decide_lane([("a" * 40, NOW - timedelta(hours=4), self.MUTED),
                                              ("b" * 40, NOW - timedelta(minutes=5), self.MUTED)], NOW), [])

    def test_the_faults_are_read_off_the_validations_logs(self):
        with tempfile.TemporaryDirectory() as d:
            def log(sha, run, text):
                os.makedirs(os.path.join(d, sha, run))
                with open(os.path.join(d, sha, run, "mac-suite.log"), "w") as f:
                    f.write("audio lane: a line the feeder logged\n" + text)
            # A check names the mute and the silence it causes: the first is the run's fault.
            log("a" * 40, (NOW - timedelta(minutes=30)).strftime("%Y%m%dT%H%M%SZ") + "-123",
                f"::error::audio lane dead before the microphone test: {self.MUTED}\n"
                f"::error::audio lane dead before the microphone test: {self.SILENT % 144000}\n")
            log("b" * 40, (NOW - timedelta(hours=5)).strftime("%Y%m%dT%H%M%SZ") + "-124",
                f"::error::audio lane dead after the microphone test: {self.MUTED}\n")
            log("c" * 40, "not-a-run", f"::error::audio lane dead before the microphone test: {self.MUTED}\n")
            # What ci-audio-lane.sh start writes, its check's `when` being `started`.
            log("d" * 40, (NOW - timedelta(minutes=20)).strftime("%Y%m%dT%H%M%SZ") + "-125",
                f"input audio device set to \"BlackHole 2ch\"\n::error::audio lane dead started the microphone test: {self.MUTED}\n")
            # What start writes when it refuses a lane already running, as scripts/ci-audio-lane.sh words it.
            log("e" * 40, (NOW - timedelta(minutes=10)).strftime("%Y%m%dT%H%M%SZ") + "-126",
                f"::error::audio lane already started: {self.REFUSED}\n")
            # A name of a run's shape that is no time, and a run with no log yet: neither stops the read.
            log("f" * 40, "20261308T110000Z-4", f"::error::audio lane dead before the microphone test: {self.MUTED}\n")
            os.makedirs(os.path.join(d, "f" * 40, (NOW - timedelta(minutes=5)).strftime("%Y%m%dT%H%M%SZ") + "-127"))
            old = os.environ.get("TOPO_VALIDATE_LOGS")
            os.environ["TOPO_VALIDATE_LOGS"] = d
            try:
                out = janitor.Shell.lane_faults(None, NOW)
            finally:
                if old is None:
                    os.environ.pop("TOPO_VALIDATE_LOGS")
                else:
                    os.environ["TOPO_VALIDATE_LOGS"] = old
        self.assertEqual(sorted(out), [("a" * 40, NOW - timedelta(minutes=30), self.MUTED),
                                       ("d" * 40, NOW - timedelta(minutes=20), self.MUTED),
                                       ("e" * 40, NOW - timedelta(minutes=10), self.REFUSED)])


class Pool(unittest.TestCase):
    """A vm-linux job runnable and unserved past POOL_WAIT is said; one blocked
    on `needs`, held by a concurrency group, or beside a job in progress is not."""

    def prun(self, *js, prs=(578,)):
        return {"id": 41790277897, "name": "PR validate", "prs": list(prs), "jobs": list(js)}

    def pjob(self, name, status, created, completed=None, labels=("vm-linux",)):
        return {"name": name, "status": status, "labels": list(labels),
                "created_at": ago(created), "completed_at": ago(completed) if completed else None}

    RUNNERS = [{"status": "offline", "busy": False}] * 4

    def test_a_job_queued_past_the_wait_is_said(self):
        line = janitor.decide_pool([self.prun(self.pjob("select", "queued", timedelta(minutes=41)))], self.RUNNERS, NOW)
        self.assertIn("vm-linux pool is not serving", line)
        self.assertIn("select for #578 (run 41790277897), waiting 41 min", line)
        self.assertIn("0 online (0 busy), 4 offline", line)

    def test_a_job_queued_inside_the_wait_is_not(self):
        self.assertIsNone(janitor.decide_pool([self.prun(self.pjob("select", "queued", timedelta(minutes=20)))], [], NOW))

    def test_the_wait_runs_from_the_last_job_ending(self):
        # review_gate was created with the run, but only became runnable when reviewer_ran ended.
        run = self.prun(self.pjob("reviewer_ran", "completed", timedelta(minutes=50), timedelta(minutes=5)),
                        self.pjob("review_gate", "queued", timedelta(minutes=50)))
        self.assertIsNone(janitor.decide_pool([run], [], NOW))

    def test_a_job_runnable_since_its_predecessor_ended_waits_from_then(self):
        run = self.prun(self.pjob("review_cap", "completed", timedelta(minutes=90), timedelta(minutes=60)),
                        self.pjob("reviewer_ran", "completed", timedelta(minutes=90), timedelta(minutes=40)),
                        self.pjob("review_gate", "queued", timedelta(minutes=90)))
        self.assertIn("review_gate for #578 (run 41790277897), waiting 40 min", janitor.decide_pool([run], [], NOW))

    def test_a_run_with_a_job_in_progress_waits_on_nothing(self):
        run = self.prun(self.pjob("codex", "in_progress", timedelta(minutes=50)),
                        self.pjob("post_feedback", "queued", timedelta(minutes=50)))
        self.assertIsNone(janitor.decide_pool([run], [], NOW))

    def test_pending_and_other_labels_are_not_the_pool(self):
        runs = [self.prun(self.pjob("codex", "pending", timedelta(hours=2))),
                self.prun(self.pjob("build", "queued", timedelta(hours=2), labels=("toolbox",)))]
        self.assertIsNone(janitor.decide_pool(runs, [], NOW))

    def test_the_oldest_is_named_and_all_are_counted(self):
        runs = [self.prun(self.pjob("select", "queued", timedelta(minutes=35)), prs=(579,)),
                self.prun(self.pjob("review_cap", "queued", timedelta(minutes=90)), prs=())]
        line = janitor.decide_pool(runs, [], NOW)
        self.assertIn("2 vm-linux jobs", line)
        self.assertIn("review_cap for no PR", line)


class Stuck(unittest.TestCase):
    """The PRs that wait on something nobody is going to do: a dev build never
    recut, a run cancelled inside the reviewer, a conflict with no engineer to
    resolve it, and a passed review left unmerged."""

    # (b) A run cancelled in the reviewer chain alone: #545 (codex past its time
    # limit, no verdict) and #565 (a verdict posted, then codex past its limit).
    def chain_cancelled(self, post_feedback="skipped"):
        return jobs(select="success", test="success", review_cap="success", codex="cancelled",
                    post_feedback=post_feedback, reviewer_ran="failure", review_gate="failure")

    def test_a_run_cancelled_inside_the_reviewer_reruns_codex_once(self):
        for pf in ("skipped", "success"):
            j = self.chain_cancelled(pf)
            w = janitor.decide_pr(pr(), run("cancelled"), j, {}, NOW)
            self.assertEqual(kinds(w), ["rerun"], pf)
            self.assertEqual(w[0]["job_id"], job_id(j, "codex"))
            self.assertIn("cancelled inside the reviewer", w[0]["text"])

    def test_after_its_one_rerun_a_reviewer_cancelled_again_is_reported_red(self):
        w = janitor.decide_pr(pr(), run("cancelled"), self.chain_cancelled(), {"rerun": {f"7:{HEAD}": {}}}, NOW)
        self.assertEqual(kinds(w), ["report:red"])

    def test_a_cancel_outside_the_reviewer_is_still_the_runs_own(self):
        j = jobs(select="success", test="cancelled", review_cap="success", codex="skipped", reviewer_ran="failure")
        w = janitor.decide_pr(pr(), run("cancelled"), j, {}, NOW)
        self.assertEqual((kinds(w), w[0]["job_id"]), (["rerun"], None), "the run whole, not codex")
        j = jobs(select="success", test="success", review_cap="success", codex="success", reviewer_ran="cancelled",
                 review_gate="cancelled", extra="cancelled")
        w = janitor.decide_pr(pr(), run("cancelled"), j, {}, NOW)
        self.assertEqual((kinds(w), w[0]["job_id"]), (["rerun"], None), "the run whole, not codex")

    def test_a_reviewer_cancelled_inside_the_settle_waits(self):
        self.assertEqual(janitor.decide_pr(pr(), run("cancelled", since=timedelta(minutes=3)), self.chain_cancelled(), {}, NOW), [])

    # (c) Conflicts with main, its engineer gone.
    def test_a_ready_pr_that_conflicts_with_main_and_has_no_session_is_reported(self):
        dirty = pr(mergeStateStatus="DIRTY", headRefName="buddy/on-device-model")
        w = janitor.decide_pr(dirty, None, [], {}, NOW, sessions={"topo-other", "buddy-janitor"})
        self.assertIn("report:dirty", kinds(w))
        self.assertIn("topo-on-device-model", next(x["text"] for x in w if x["key"].startswith("7:dirty")))

    def test_a_conflicted_pr_with_no_run_is_not_told_a_push_starts_one(self):
        w = janitor.decide_pr(pr(mergeStateStatus="DIRTY"), None, [], {}, NOW, sessions={"topo-x"})
        self.assertIn("none starts while it conflicts with main", w[0]["text"])

    def test_a_conflict_is_left_to_a_session_that_stands_or_one_that_could_not_be_read(self):
        dirty = pr(mergeStateStatus="DIRTY", headRefName="buddy/on-device-model")
        for sessions in ({"topo-on-device-model"}, {"on-device-model"}, None):
            self.assertNotIn("report:dirty", kinds(janitor.decide_pr(dirty, None, [], {}, NOW, sessions=sessions)), sessions)

    def test_a_draft_or_a_pr_that_does_not_conflict_is_not_reported_dirty(self):
        for p_ in (pr(mergeStateStatus="DIRTY", isDraft=True), pr(mergeStateStatus="UNKNOWN"), pr(mergeStateStatus="BLOCKED")):
            self.assertNotIn("report:dirty", kinds(janitor.decide_pr(p_, None, [], {}, NOW, sessions=set())))

    def test_dirty_is_in_the_fingerprint_so_it_is_said_once_per_head(self):
        a = janitor.pr_fingerprint(pr(), None, [], ["dirty"])
        # An engineer's session going away at the same head is a new line.
        self.assertNotEqual(a, janitor.pr_fingerprint(pr(), None, [], []))
        self.assertNotEqual(janitor.pr_fingerprint(pr(), None, [], ["dirty", "norun"]),
                            janitor.pr_fingerprint(pr(), None, [], ["norun"]))
        self.assertEqual(a, janitor.pr_fingerprint(pr(updatedAt=ago(timedelta(minutes=1))), None, [], ["dirty"]))
        self.assertNotEqual(a, janitor.pr_fingerprint(pr(headRefOid="fff0000"), None, [], ["dirty"]))

    # (d) A review that passed with P2s alone: Codex's verdict is `blocking: false`, so
    # review_gate is green, and a green run with every box ticked is merged.
    def test_a_passed_review_with_every_box_ticked_is_merged(self):
        j = jobs(select="success", test="success", review_cap="success", codex="success", post_feedback="success",
                 reviewer_ran="success", review_gate="success")
        w = janitor.decide_pr(pr(body="- [x] suite\n- [x] device: the phone"), run(), j, {}, NOW)
        self.assertEqual(kinds(w), ["merge"])

    # (a) A dev slot behind its PR.
    def test_a_slot_serving_another_commit_than_the_head_is_stale(self):
        slots = [{"slot": "pr-7", "commit": "2ebe731"}, {"slot": "pr-8", "commit": HEAD[:7]},
                 {"slot": "pr-9", "commit": "1234567"}, {"slot": "main", "commit": "aaaaaaa"}, "junk",
                 {"slot": "pr-10", "commit": None}]
        prs = [pr(), pr(number=8), pr(number=11), pr(number=10)]
        self.assertEqual([(p_["number"], c, sl) for p_, c, sl in janitor.decide_slots(prs, slots)], [(7, "2ebe731", "pr-7")])
        self.assertEqual(janitor.decide_slots(prs, {"x": 1}), [])

    # A batch build carries each PR it lists at that PR's head; the newest build carrying a PR is the one it is tested on.
    def test_a_batch_build_carries_each_pr_it_lists_at_its_head(self):
        other = "fedcba9" + "1" * 33
        batch = {"slot": "integration", "commit": "abcdef0", "prs": [
            {"pr": 7, "head": other}, {"pr": 8, "head": HEAD}, {"pr": True, "head": HEAD}, {"pr": 12, "head": "nope"}, "junk"]}
        slots = [batch, {"slot": "pr-7", "commit": HEAD[:7]}, {"slot": "pr-9", "commit": "1234567"}]
        self.assertEqual(janitor.carried_slots(slots), {7: (other, "integration"), 8: (HEAD, "integration"), 9: ("1234567", "pr-9")})
        prs = [pr(), pr(number=8), pr(number=12)]
        self.assertEqual([(p_["number"], c, sl) for p_, c, sl in janitor.decide_slots(prs, slots)], [(7, other, "integration")])
        # A prototype build is no PR's device build, though it lists the PRs it carries.
        self.assertEqual(janitor.carried_slots([{"slot": "prototype", "commit": "abcdef0", "prototype": batch["prs"]}]), {})
        # Its own pr-7 build, newer than the batch, is the one #7 is tested on.
        self.assertEqual(janitor.decide_slots(prs, [slots[1], batch]), [])
        self.assertEqual(janitor.served_slots(slots), {7: HEAD[:7], 9: "1234567"}, "the batch is no PR's own slot")


class TickedFirst(unittest.TestCase):
    """Sam tests a PR once: a ticked device box over a PR that is not merging leads the report."""
    TICKED = "- [x] suite\n- [x] device: the phone shows it"

    def test_a_ticked_pr_that_conflicts_is_reported_even_with_its_session_standing(self):
        dirty = pr(mergeStateStatus="DIRTY", body=self.TICKED)
        for sessions in ({"topo-x"}, None):
            w = [x for x in janitor.decide_pr(dirty, None, [], {}, NOW, sessions=sessions) if x["key"].startswith("7:dirty:")]
            self.assertEqual(len(w), 1, sessions)
            self.assertNotIn("no session", w[0]["text"], "a standing or unread session is not said to be gone")
        w = [x for x in janitor.decide_pr(dirty, None, [], {}, NOW, sessions=set()) if x["key"].startswith("7:dirty:")]
        self.assertIn("no session topo-x or x stands", w[0]["text"])

    def test_every_hold_but_more_boxes_leads_and_only_with_a_ticked_box(self):
        ticked, unticked = pr(body=self.TICKED), pr(body="- [x] suite\n- [ ] device: the phone")
        for cond in ("verdict", "cap", "red", "spent", "cancelled", "norun", "idle", "dirty", "label"):
            self.assertTrue(janitor.leads(ticked, [cond]), cond)
            self.assertTrue(janitor.leads(ticked, ["boxes", cond]), cond)
            self.assertFalse(janitor.leads(unticked, [cond]), cond)
        self.assertFalse(janitor.leads(ticked, ["boxes"]))
        self.assertFalse(janitor.leads(ticked, []))

    def test_a_ticked_draft_never_leads(self):
        draft = pr(isDraft=True, body="- [x] device: one\n- [x] device: two\n- [ ] device: three")
        for cond in ("draft", "dirty"):
            self.assertFalse(janitor.leads(draft, [cond]), cond)

    def test_a_device_box_ticked_since_moves_the_fingerprint_at_the_same_count(self):
        before = pr(body="- [x] suite\n- [ ] device: phone")
        after = pr(body="- [ ] suite\n- [x] device: phone")
        self.assertNotEqual(janitor.pr_fingerprint(before, None, [], ["verdict"]),
                            janitor.pr_fingerprint(after, None, [], ["verdict"]))

    def test_an_untouched_pr_keeps_the_fingerprint_it_had(self):
        p_ = pr(body="- [ ] suite")
        self.assertEqual(janitor.pr_fingerprint(p_, None, [], ["verdict"]),
                         janitor.fingerprint(HEAD, 1, [], "main", "", None, None, [], ["verdict"]))

    def test_a_ticked_draft_is_reported_and_its_conflict_with_it(self):
        self.assertEqual(kinds(janitor.decide_pr(pr(isDraft=True, body=self.TICKED), None, [], {}, NOW)), ["report:draft"])
        dirty = pr(isDraft=True, mergeStateStatus="DIRTY", body=self.TICKED)
        self.assertEqual(kinds(janitor.decide_pr(dirty, None, [], {}, NOW, sessions={"topo-x"})), ["report:draft", "report:dirty"])
        self.assertEqual(janitor.decide_pr(pr(isDraft=True, mergeStateStatus="DIRTY"), None, [], {}, NOW, sessions=set()), [])

    def test_a_report_of_one_line_is_that_line_bare(self):
        line = "#735 (buddy/press-gesture): validate green for 3 h, 1 Proof box unticked; the merge waits on them."
        self.assertEqual(janitor.notice_text([line]), line)
        self.assertEqual(janitor.notice_text(["a", "b"]), "- a\n- b")

    def test_leading_lines_survive_the_delivery_cap(self):
        lead = [janitor.LEAD + "#7 is a draft"]
        state = {"pending": lead + [f"line {i}" for i in range(janitor.PENDING_MAX + 50)]}
        janitor.deliver(PmRunning(), state, NOW, dry=True, log=lambda t: None)
        self.assertEqual(state["undelivered"], [])
        state = {"pending": lead + [f"line {i}" for i in range(janitor.PENDING_MAX + 50)]}
        sent = []
        janitor.deliver(PmRunning(), state, NOW, dry=True, log=sent.append)
        text = "\n".join(sent)
        self.assertIn("#7 is a draft", text)
        self.assertIn(f"line {janitor.PENDING_MAX + 49}", text)
        self.assertNotIn("- line 0\n", text)
        self.assertIn("older lines not delivered in time were dropped", text)

    def test_a_dropped_message_carries_its_leading_lines_on(self):
        old = {"id": "a", "at": "x", "lines": [janitor.LEAD + "#7 is a draft"] + [f"old {i}" for i in range(10)]}
        state = {"undelivered": [old], "pending": [f"new {i}" for i in range(janitor.PENDING_MAX)]}
        sent = []
        janitor.deliver(PmRunning(), state, NOW, dry=True, log=sent.append)
        text = "\n".join(sent)
        self.assertIn("#7 is a draft", text)
        self.assertNotIn("old 3", text)
        self.assertIn("12 older lines", text)

    def test_a_ticked_device_box_is_told_apart_from_an_unticked_one(self):
        self.assertTrue(janitor.ticked_device(self.TICKED))
        self.assertFalse(janitor.ticked_device("- [x] suite\n- [ ] device: the phone"))
        self.assertFalse(janitor.ticked_device("- [x] devices: not a box"))


class DeviceBoxes(unittest.TestCase):
    """Step 8's counting: which results verify which box, and how many respondents they are."""

    def ticks(self, comments, p=None, b=None):
        return janitor.decide_ticks([(b or build(), comments)], [p or boxed()])

    def test_one_passing_result_ticks_a_box_that_asks_for_no_count(self):
        w = self.ticks([result()])
        self.assertEqual([x["kind"] for x in w], ["tick"])
        self.assertEqual((w[0]["number"], w[0]["head"], w[0]["box"]), (7, HEAD, " " + BOX))
        self.assertIn("issuecomment-10", w[0]["comment"])
        self.assertIn("samdu/topo-link#3", w[0]["text"])
        self.assertNotIn("raw output", w[0]["comment"] + w[0]["text"], "nothing a comment pasted travels")

    def test_no_result_and_a_result_for_another_check_tick_nothing(self):
        self.assertEqual(self.ticks([]), [])
        self.assertEqual(self.ticks([result(check="maps")]), [])

    def test_a_box_that_asks_for_two_wants_two_respondents(self):
        two = boxed("(2)")
        self.assertEqual(self.ticks([result()], two), [], "one is not two")
        self.assertEqual(self.ticks([result(), result(at=20)], two), [], "one device answering twice is one respondent")
        again = result(at=20, device="iphone 15 pro “Sam’s iPhone”")
        self.assertEqual(self.ticks([result(), again], two), [], "one device written two ways is one respondent")
        ipad = result(at=20, device='iPad Pro (M4), "Sam\'s iPad"')
        w = self.ticks([result(), ipad], two)
        self.assertEqual([x["kind"] for x in w], ["tick"], "one author on two devices is two")
        self.assertIn("2 respondents", w[0]["text"])
        self.assertIn("issuecomment-10", w[0]["comment"])
        self.assertIn("issuecomment-20", w[0]["comment"])
        other = result(at=20, author="natasha", assoc="COLLABORATOR")
        self.assertEqual([x["kind"] for x in self.ticks([result(), other], two)], ["tick"], "two authors on one device model are two")

    def test_a_result_that_names_no_device_or_two_is_no_pass_and_holds_until_its_author_answers_whole(self):
        held = lambda cs, p=None: [x["kind"] for x in self.ticks(cs, p)]
        self.assertEqual(held([result(device=None)]), ["report"])
        self.assertEqual(held([result(body="## result: log\ndevice: iPhone\ndevice: iPad\nstatus: pass\n")]), ["report"])
        self.assertEqual(held([result(device="“…”")]), ["report"], "a device of punctuation alone names none")
        self.assertEqual(held([result(), result(device=None, status="fail", at=20)]), ["report"])
        self.assertEqual(held([result(device=None), result(at=20)]), ["tick"], "its author's whole result replaces it")
        self.assertEqual(self.ticks([result(device=None), result(at=20)], boxed("(2)")), [], "and one author is not two by leaving the device out")
        self.assertEqual(held([result(device=None, author="natasha", assoc="COLLABORATOR"), result(at=20)]), ["report"], "another author's does not")

    def test_a_build_with_no_result_a_day_after_it_was_opened_is_said_for_the_pr_it_holds(self):
        """samdu/topo-link#66: a tested build with no device result sat four days unsaid."""
        old = dict(build(), createdAt=ago(janitor.BUILD_SILENT + timedelta(minutes=1)))
        silent = lambda cs, p=None, b=old: janitor.decide_silent([(b, cs)], [p or boxed()], NOW)
        w = silent([])
        self.assertEqual([(x["number"], x["key"]) for x in w], [(7, f"7:build-silent:3:{HEAD}")])
        self.assertIn("samdu/topo-link#3 (Build 404650 (21b2755)) has had no device result in the 24 h", w[0]["text"])
        plain = {"author": {"login": "samdu"}, "authorAssociation": "OWNER", "body": "Sam is out today.",
                 "createdAt": ago(timedelta(hours=1)), "url": "u"}
        self.assertEqual(silent([plain]), w, "a comment that is no result is no result")
        self.assertEqual(silent([result()]), [], "a pass")
        self.assertEqual(silent([result(status="fail")]), [], "a fail is a result too")
        self.assertEqual(silent([result(body="## Results: build 404650\n\n| check | result |\n|---|---|\n| log | fail |\n")]), [],
                         "a summary of the build is a result too")
        self.assertEqual(silent([result(check="another")]), silent([]), "a result for no check of this issue")
        self.assertEqual(silent([], b=dict(build(), createdAt=ago(janitor.BUILD_SILENT - timedelta(minutes=1)))), [], "younger")
        self.assertEqual(silent([], b=build()), [], "an issue whose age cannot be read")
        self.assertEqual(silent([], b=dict(build(), createdAt="not-a-date")), [], "an age that is not a date passes over that issue")
        bad = dict(build(number=4), createdAt="not-a-date")
        self.assertEqual([x["key"] for x in janitor.decide_silent([(bad, []), (old, [])], [boxed()], NOW)], [f"7:build-silent:3:{HEAD}"],
                         "and no other issue")
        # The box rules are decide_ticks': a box two checks of one issue name stands for neither.
        dup = dict(build(checks=(("log", 7, HEAD[:7], BOX), ("again", 7, HEAD[:7], BOX))), createdAt=old["createdAt"])
        self.assertEqual(silent([], b=dup), [])
        self.assertEqual(silent([], p=boxed("(0)")), [], "a box that asks for none")
        self.assertEqual(silent([], p=boxed(headRefOid="f" * 40)), [], "the PR has moved from the build's head")
        self.assertEqual(silent([], p=pr(body="- [x] device: " + BOX)), [], "its box is ticked")

    def test_a_summary_of_the_builds_results_is_a_result_for_each_check_it_has_a_row_for(self):
        """samdu/topo-link#52 and #53: Topo answered a build with one summary, not a comment per check."""
        def summary(rows, heading="## Results: build 404650 (21b2755)", device=None, at=10, author="samdu", assoc="OWNER"):
            body = heading + "\n" + (f"device: {device}\n" if device else "iPhone, AirPods (route BluetoothHFP), Phonon voice.\n") \
                   + "\n| check | result |\n|---|---|\n" + "".join(f"| {n} | {r} |\n" for n, r in rows) \
                   + "\n### log: details\n```\n## result: log\nstatus: fail\n```\n"
            return result(body=body, at=at, author=author, assoc=assoc)
        kinds_of = lambda cs, p=None, b=None: [x["kind"] for x in self.ticks(cs, p, b)]
        self.assertEqual(kinds_of([summary([("log", "**pass**")])]), ["tick"])
        self.assertEqual(kinds_of([summary([("log", "pass")], heading="## Results: build 404650")]), ["tick"])
        two = build(checks=(("log", 7, HEAD[:7], BOX), ("other", 7, HEAD[:7], "another thing only a phone shows")))
        w = self.ticks([summary([("other", "pass"), ("log", "**pass**")])], b=two)
        self.assertEqual(sorted(x["box"].strip() for x in w if x["kind"] == "tick"), sorted([BOX, "another thing only a phone shows"]))
        for said in ("**fail**", "pass, with a note", "fail (Topo suspended behind the lock)"):
            self.assertEqual(kinds_of([summary([("log", said)])]), ["report"], said)
        for said in ("**could not run**: speech waits for the whole reply", "not run"):
            self.assertEqual(kinds_of([summary([("log", said)])]), [], said)
        self.assertEqual(kinds_of([summary([("other", "pass")])]), [], "a row for another check is nothing for this one")
        # A comment that is no summary of this build is read as any other: its rows pass nothing, and the
        # result's heading it quotes lower down is a fail.
        for heading in ("## Results: build 404651 (21b2755)", "Results: build 404650", "## Results: build 404650 and more"):
            self.assertEqual(kinds_of([summary([("log", "pass")], heading=heading)]), ["report"], heading)
        self.assertEqual(kinds_of([summary([("log", "pass")], assoc="NONE")]), [])
        # A row outside the first `| check | result |` table is not read.
        loose = result(body="## Results: build 404650\n\n| log | pass |\n")
        self.assertEqual(kinds_of([loose]), [])
        # Only a bare or bold `pass` passes: marks inside or around it are something else.
        for said in ("p_ass", "`pass`", "_pass_", "*pass*", "PASS", "pass."):
            self.assertEqual(kinds_of([summary([("log", said)])]), ["report"], said)
        # A summary of this build with no `| check | result |` table is no result, and nothing
        # under it is read as one.
        bare = result(body="## Results: build 404650\n\nAll fine.\n\n## result: log\nstatus: fail\n")
        self.assertEqual(kinds_of([bare]), [])
        self.assertEqual(janitor.build_results([bare], build()), [])
        # The heading on a later line is no summary: its rows are nothing.
        later = result(body="Here are the results.\n## Results: build 404650\n\n| check | result |\n|---|---|\n| log | pass |\n")
        self.assertEqual(kinds_of([later]), [])
        # Only the first table is read: a second that says otherwise is nothing.
        twice = result(body="## Results: build 404650\n\n| check | result |\n|---|---|\n| log | pass |\n\n"
                            "| check | result |\n|---|---|\n| log | fail |\n")
        self.assertEqual(kinds_of([twice]), ["tick"])
        # Summary against summary: the newer stands, either way round.
        self.assertEqual(kinds_of([summary([("log", "pass")], at=10), summary([("log", "fail")], at=20)]), ["report"])
        self.assertEqual(kinds_of([summary([("log", "fail")], at=10), summary([("log", "pass")], at=20)]), ["tick"])
        # A summary earlier than a per-check result: the per-check one, naming its device, replaces it.
        self.assertEqual(kinds_of([summary([("log", "pass")], at=10), result(status="fail", at=20)]), ["report"])
        self.assertEqual(kinds_of([summary([("log", "fail")], at=10), result(at=20)]), ["tick"])
        self.assertEqual(kinds_of([summary([("log", "pass")], at=10), result(at=20)]), ["tick"])
        # Newest per respondent: a later fail holds, a later pass replaces a fail.
        self.assertEqual(kinds_of([summary([("log", "pass")]), result(status="fail", device=None, at=20)]), ["report"])
        self.assertEqual(kinds_of([summary([("log", "fail")]), result(at=20)]), ["tick"], "its author's whole result replaces it")

    def test_a_summary_that_names_no_device_is_never_a_second_respondent_of_its_author(self):
        summary = result(body="## Results: build 404650\nan iPhone\n\n| check | result |\n|---|---|\n| log | pass |\n", at=20)
        named = lambda d, at: result(body=f"## Results: build 404650\ndevice: {d}\n\n| check | result |\n|---|---|\n| log | pass |\n", at=at)
        self.assertEqual([r["who"] for r in janitor.build_results([summary], build())], [("samdu", "")])
        self.assertEqual(self.ticks([summary, result(at=10)], boxed("(2)")), [], "one phone's summary and its result are one")
        self.assertEqual(self.ticks([result(at=10), summary], boxed("(2)")), [], "in either order")
        older = result(body="## Results: build 404650\n\n| check | result |\n|---|---|\n| log | pass |\n", at=10)
        self.assertEqual(self.ticks([older, result(at=20)], boxed("(2)")), [], "a summary before its author's named pass")
        self.assertEqual([x["kind"] for x in self.ticks([summary, result(at=30, author="natasha", assoc="COLLABORATOR")], boxed("(2)"))], ["tick"])
        self.assertEqual([x["kind"] for x in self.ticks([named("iPhone", 10), named("iPad", 20)], boxed("(2)"))], ["tick"],
                         "summaries that name two devices are two")
        self.assertEqual([r["who"] for r in janitor.build_results([named("iPad", 20)])], [],
                         "with no build to judge its number against, a summary is no result")

    def test_a_box_that_asks_for_none_is_never_ticked(self):
        self.assertEqual(self.ticks([result()], boxed("(0)")), [])

    def test_a_fail_holds_the_box_until_that_respondent_passes(self):
        ipad = 'iPad Pro (M4), "Sam\'s iPad"'
        w = self.ticks([result(), result(status="fail", device=ipad, at=20)])
        self.assertEqual([x["kind"] for x in w], ["report"], "another respondent's pass does not outvote a fail")
        self.assertIn("failed", w[0]["text"])
        self.assertTrue(w[0]["key"].endswith(":" + HEAD))
        w = self.ticks([result(), result(status="fail", at=20)])
        self.assertEqual([x["kind"] for x in w], ["report"], "a later fail replaces the same respondent's pass")
        w = self.ticks([result(status="fail"), result(at=20)])
        self.assertEqual([x["kind"] for x in w], ["tick"], "and a later pass replaces its fail")
        w = self.ticks([result(status="fail"), result(status=None, at=20)])
        self.assertEqual([x["kind"] for x in w], ["report"], "a result with no status replaces nothing")

    def test_a_pass_is_a_comments_first_line_and_the_lines_directly_under_it(self):
        own = "## result: log\ndevice: iPhone\n"
        for body in ("looks fine to me, log passes\n",
                     "## check: log\ndevice: iPhone\nstatus: pass\n",
                     "Reply as `## result: log` with the output.\n",
                     "status: pass\ndevice: iPhone\n"):
            self.assertEqual(self.ticks([result(body=body)]), [], "no result at all: " + body)
        for body in ("## result: log\nlooks fine to me\n",
                     own + "\nstatus: pass\n",
                     "## result: log\n\ndevice: iPhone\nstatus: pass\n",
                     own + "\n```\nstatus: pass\n```\n",
                     "```\n## result: log\ndevice: iPhone\nstatus: pass\n```\n",
                     "~~~\n## result: log\ndevice: iPhone\nstatus: pass\n~~~\n",
                     "<!--\n## result: log\ndevice: iPhone\nstatus: pass\n-->\n",
                     "> ## result: log\n> device: iPhone\n> status: pass\n",
                     "Here it is:\n## result: log\ndevice: iPhone\nstatus: pass\n",
                     "\n## result: log\ndevice: iPhone\nstatus: pass\n",
                     " ## result: log\ndevice: iPhone\nstatus: pass\n",
                     "\ufeff## result: log\ndevice: iPhone\nstatus: pass\n",
                     "## result: log and maps\ndevice: iPhone\nstatus: pass\n",
                     "## Result: log\ndevice: iPhone\nstatus: pass\n",
                     "### result: log\ndevice: iPhone\nstatus: pass\n",
                     "## result: log\ndevice: iPhone\n- status: pass\n",
                     "## result: log\ndevice: iPhone\n**status:** pass\n",
                     "## result: log\ndevice: iPhone\nstatus : pass\n",
                     "## result: log\ndevice: iPhone\n status: pass\n",
                     own + "could not finish\n\n<details>\nstatus: pass\n</details>\n"):
            w = self.ticks([result(body=body)])
            self.assertEqual([x["kind"] for x in w], ["report"], "reads as a result and is no pass: " + body)
            self.assertNotIn("iPhone", w[0]["text"])
        for body in ("## result: log  \r\ndevice: iPhone\r\nstatus: pass\r\n\r\n```\r\nstatus: fail\r\n```\r\n",
                     "## result: log\nStatus: PASS \nDevice: iPhone\n",
                     "## result: log\rdevice: iPhone\rstatus: pass\r",
                     "## result: log\u2028device: iPhone\u2028status: pass",
                     own + "status: pass\n\n````\n```\n## result: log\ndevice: iPhone\nstatus: fail\n```\n````\n"):
            self.assertEqual([x["kind"] for x in self.ticks([result(body=body)])], ["tick"], body)

    def test_a_fail_in_any_layout_replaces_that_devices_pass(self):
        for later in ("## result: log\n\ndevice: iPhone\nstatus: fail\n",
                      "## Result: log\ndevice: iPhone\nstatus: fail\n",
                      "It broke.\n\n## result: log\ndevice: iPhone\nstatus: fail\n",
                      "## result: log\ndevice: iPhone\n- status: fail\n",
                      "## result: log\rdevice: iPhone\rstatus: fail\r",
                      "## result: other\ndevice: iPhone\nstatus: pass\n\n## result: log\ndevice: iPhone\nstatus: fail\n"[len("## result: other\ndevice: iPhone\nstatus: pass\n\n") - 1:],
                      "## result: log\ndevice: iPhone\nstatus: pass\x0bstatus: fail\n"):
            w = self.ticks([result(device="iPhone"), result(body=later, at=20)])
            self.assertEqual([x["kind"] for x in w], ["report"], later)
        w = self.ticks([result(device="iPhone", at=5, body="## result: log\n\ndevice: iPhone\nstatus: fail\n"), result(device="iPhone", at=20)])
        self.assertEqual([x["kind"] for x in w], ["tick"], "and that device's later pass replaces it")

    def test_a_status_that_is_not_pass_is_a_fail(self):
        for said in ("fail", "failed", "FAIL", "fail (hung after 30 s)", "fail.", "passed", "pass?", "blocked", "pass, mostly", "paß", ""):
            w = self.ticks([result(), result(status=said, device="iPad", at=20, body=f"## result: log\ndevice: iPad\nstatus: {said}\n")])
            self.assertEqual([x["kind"] for x in w], ["report"], said)
        both = "## result: log\ndevice: iPhone\nstatus: pass\nstatus: fail\n"
        self.assertEqual([x["kind"] for x in self.ticks([result(body=both)])], ["report"], "two status lines pass only if both do")
        pasted = "## result: log\ndevice: iPhone\nstatus: fail\n\n````\n```\n## result: log\ndevice: iPhone\nstatus: pass\n```\n````\n"
        self.assertEqual([x["kind"] for x in self.ticks([result(body=pasted)])], ["report"], "a pasted pass does not overturn the result's own fail")
        other = "## result: log\ndevice: iPhone\nstatus: blocked\n\n## result: maps_links\ndevice: iPhone\nstatus: pass\n"
        self.assertEqual([x["kind"] for x in self.ticks([result(body=other)])], ["report"], "a second heading further down is not read")

    def test_each_check_is_answered_by_its_own_comment(self):
        b = build(checks=(("log", 7, HEAD[:7], BOX), ("other", 7, HEAD[:7], "another thing only a phone shows")))
        w = self.ticks([result(), result(check="other", status="fail", at=20)], b=b)
        self.assertEqual(sorted(x["kind"] for x in w), ["report", "tick"])
        self.assertEqual(next(x for x in w if x["kind"] == "tick")["box"], " " + BOX)

    def test_a_comment_by_someone_without_write_access_is_no_result(self):
        for assoc in ("NONE", "CONTRIBUTOR", "FIRST_TIME_CONTRIBUTOR", None):
            self.assertEqual(self.ticks([result(author="stranger", assoc=assoc)]), [], assoc)
        self.assertEqual(self.ticks([dict(result(), author=None)]), [])

    def test_the_box_is_matched_by_its_text_character_for_character(self):
        for near in (BOX + ".", BOX.replace("few", "couple of"), BOX.upper()):
            self.assertEqual(self.ticks([result()], b=build(checks=(("log", 7, HEAD[:7], near),))), [], near)
        self.assertEqual(self.ticks([result()], pr(body=f"- [x] device: {BOX}")), [], "a ticked box is not ticked again")
        self.assertEqual(self.ticks([result()], pr(body=f"- [ ] {BOX}")), [], "a box that is not a device box is not the janitor's")
        self.assertEqual(self.ticks([result()], pr(body=f"- [ ] device: {BOX}\n* [ ] device(2): {BOX}")), [], "two boxes of one text are neither")
        twice = build(checks=(("log", 7, HEAD[:7], BOX), ("log-again", 7, HEAD[:7], BOX)))
        self.assertEqual(self.ticks([result(), result(check="log-again")], b=twice), [], "a box two checks name is neither's")
        same = build(checks=(("log", 7, HEAD[:7], BOX), ("log", 7, HEAD[:7], "another thing only a phone shows")))
        self.assertEqual(self.ticks([result()], b=same), [], "a name given twice is no check")
        self.assertEqual(self.ticks([result()], b=build(checks=(("log", 8, HEAD[:7], BOX),))), [], "a PR that is not open")
        self.assertEqual(janitor.build_checks("## check: log\npr: samdu/other#7 at abc1234\nbox: x\n"), {}, "another repository's PR")
        self.assertEqual(janitor.build_checks("## check: log\nbox: x\n"), {}, "no PR line")
        # A batch build's issue: its intro lists each PR at the head it carried, and each check names its own PR.
        batch = ("Batch of main at 1234567 on batch/x.\npr: samdu/topo#7 at abc1234\npr: samdu/topo#8 at fedcba9\n\n"
                 "## check: one\npr: samdu/topo#7 at abc1234\nbox: a\n\n## check: two\npr: samdu/topo#8 at fedcba9\nbox: b\n")
        self.assertEqual(janitor.build_checks(batch), {"one": {"number": 7, "head": "abc1234", "box": " a"},
                                                       "two": {"number": 8, "head": "fedcba9", "box": " b"}})
        self.assertEqual(janitor.build_checks("## check: log\npr: samdu/topo#7\nbox: a\n\n## check: log\npr: samdu/topo#7 at abc1234\nbox: b\n"), {},
                         "a name given twice is none, whichever section is whole")
        self.assertEqual(janitor.build_checks("## check: log\npr: samdu/topo#7 at abc1234\n"), {}, "no box line")

    def test_a_head_that_moved_since_the_build_is_reported_and_not_ticked(self):
        w = self.ticks([result()], b=build(checks=(("log", 7, "fffffff", BOX),)))
        self.assertEqual([x["kind"] for x in w], ["report"])
        self.assertIn("fffffff", w[0]["text"])
        self.assertIn(HEAD[:7], w[0]["text"])
        self.assertEqual(self.ticks([], b=build(checks=(("log", 7, "fffffff", BOX),))), [], "said only once the results would have ticked it")
        self.assertEqual(self.ticks([result(status="fail")], b=build(checks=(("log", 7, "fffffff", BOX),))), [],
                         "a fail on another head says nothing of this one")

    def test_a_tick_changes_one_line_and_nothing_else(self):
        body = f"intro\r\n- [ ] suite\r\n  * [ ] device(2): {BOX}  \r\n- [ ] device: {BOX} and more\r\n"
        ticked = body.replace(f"* [ ] device(2): {BOX}", f"* [x] device(2): {BOX}")
        self.assertEqual(janitor.tick_box(body, f" {BOX}  "), ticked)
        self.assertIsNone(janitor.tick_box(body, " " + BOX), "the box's text is all of the line after the colon, the spaces at its end included")
        self.assertIsNone(janitor.tick_box(body, "something else"))
        self.assertIsNone(janitor.tick_box(None, BOX))
        self.assertEqual(janitor.device_boxes(body), [(f" {BOX}  ", 2), (f" {BOX} and more", 1)])
        self.assertEqual(janitor.device_boxes(ticked), [(f" {BOX} and more", 1)])
        self.assertEqual(janitor.device_boxes("- [ ] Device: x\n- [ ] device x\n- [ ] device(two): x\n- [x] device: x"), [])
        self.assertEqual(janitor.device_boxes("- [ ] device(" + "9" * 5000 + "): x"), [], "a count past three digits is no device box")
        self.assertEqual(janitor.device_boxes("- [ ] device(999):x\t \r\n- [ ] device:\n"), [("x\t ", 999), ("", 1)])
        longer = build(checks=(("log", 7, HEAD[:7], BOX[:20]),))
        self.assertEqual(self.ticks([result()], b=longer), [], "a check whose text only begins the box's is not its check")
        self.assertEqual([x["kind"] for x in self.ticks([result()], boxed(headRefOid=HEAD[:5]))], ["report"], "a head shorter than the check's is not the head it names")
        self.assertIsNone(janitor.tick_box(f"- [ ] device: {BOX}\n- [ ] device(2): {BOX}", " " + BOX), "two boxes of one text are neither")
        for line in ("- [ ] device: x", "- [ ] device(3): x"):
            self.assertEqual(janitor.unchecked_boxes(line), 1, "the box still holds the merge")

    def test_an_untick_changes_that_one_line_back(self):
        body = f"intro\r\n- [x] suite\r\n  * [ ] device(2): {BOX}  \r\n- [x] device: {BOX} and more\r\n"
        ticked = janitor.tick_box(body, f" {BOX}  ")
        self.assertEqual(janitor.untick_box(ticked, f" {BOX}  "), body)
        self.assertIsNone(janitor.untick_box(body, f" {BOX}  "), "a box that is not ticked is not unticked")
        self.assertIsNone(janitor.untick_box(ticked, " " + BOX))
        self.assertIsNone(janitor.untick_box(f"- [x] device: x\n- [x] device(2): x", " x"), "two ticked boxes of one text are neither")

    def test_the_spacing_of_a_box_is_part_of_its_text(self):
        """Finding 7: `- [ ] device:  foo` and `box: foo` are two texts."""
        check = build(checks=(("log", 7, HEAD[:7], "foo"),))   # the issue's line is `box: foo`
        self.assertEqual([x["kind"] for x in self.ticks([result()], pr(body="- [ ] device: foo"), check)], ["tick"])
        for line in ("- [ ] device:  foo", "- [ ] device:foo", "- [ ] device:\tfoo", "- [ ] device: foo ", "- [ ] device: foo\t", "- [ ] device: f oo"):
            self.assertEqual(self.ticks([result()], pr(body=line + "\n"), check), [], repr(line))
        self.assertEqual([x["kind"] for x in self.ticks([result()], pr(body="- [ ] device: foo\r\n"), check)], ["tick"], "a line's ending is no part of it")
        for box in ("box:foo", "box:  foo", "box: foo ", "box: foo\t"):
            b = dict(check, body=check["body"].replace("box: foo", box))
            self.assertEqual(self.ticks([result()], pr(body="- [ ] device: foo"), b), [], repr(box))
        self.assertEqual(janitor.build_checks("## check: log\npr: samdu/topo#7 at abc1234\nbox:   \n"), {}, "a box line of spaces alone quotes nothing")

    def test_a_respondents_newest_result_is_its_newest_on_any_build_issue(self):
        """Finding 4: a fail on one build's issue, then that respondent's pass
        on another's at the same head, is a pass."""
        later = dict(build(), number=4, title="Build 404700 (21b2755)")
        there = lambda **kw: dict(result(**kw), url=f"https://github.com/samdu/topo-link/issues/4#issuecomment-{kw.get('at', 10)}")
        both = lambda on3, on4, p=None: janitor.decide_ticks([(build(), on3), (later, on4)], [p or boxed()])
        for order in (lambda a, b: [(build(), a), (later, b)], lambda a, b: [(later, b), (build(), a)]):
            w = janitor.decide_ticks(order([result(status="fail")], [there(at=20)]), [boxed()])
            self.assertEqual([x["kind"] for x in w], ["tick"], "the fail is that respondent's older result")
            self.assertIn("issues/4#issuecomment-20", w[0]["comment"])
            self.assertNotIn("issuecomment-10", w[0]["comment"])
        self.assertEqual([x["kind"] for x in both([result()], [there(status="fail", at=20)])], ["report"], "a later fail on the other issue holds")
        w = both([result(status="fail", device="iPad")], [there(at=20)])
        self.assertEqual([x["kind"] for x in w], ["report"], "another respondent's fail there still holds")
        self.assertIn("failed on samdu/topo-link#3", w[0]["text"])
        self.assertEqual([x["kind"] for x in both([result(device=None)], [there(at=20)])], ["tick"], "a fail of no device is replaced by its author's whole result on either")
        self.assertEqual(both([result()], [there(at=20)], boxed("(2)")), [], "one respondent on two issues is one")
        w = both([result()], [there(at=20, device="iPad")], boxed("(2)"))
        self.assertEqual([x["kind"] for x in w], ["tick"], "and two respondents, one on each, are two")
        self.assertIn("log on samdu/topo-link#3 and log on samdu/topo-link#4", w[0]["text"])
        elsewhere = dict(build(checks=(("log", 7, "fffffff", BOX),)), number=4, title="Build 404700 (fffffff)")
        w = janitor.decide_ticks([(build(), [result(status="fail")]), (elsewhere, [there(at=20)])], [boxed()])
        self.assertEqual([(x["kind"], x["why"]) for x in w], [("report", "moved"), ("report", "failed")], "a pass on another head replaces nothing at this one")
        same = dict(result(status="fail"), createdAt=there(at=20)["createdAt"])
        self.assertEqual([x["kind"] for x in both([same], [there(at=20)])], ["report"], "of two at one moment the fail is the later")

    def test_a_heading_that_names_a_check_wrongly_ends_the_section_above_and_is_no_check(self):
        whole = "pr: samdu/topo#7 at abc1234\nbox: x\n"
        for heading in ("## check: BAD", "## check:", "## check: two words", "## Check: log", "##check: log", "## check : log", "## check: -log"):
            body = f"## check: log\nSteps, and no pr or box line.\n\n{heading}\n{whole}"
            self.assertEqual(janitor.build_checks(body), {}, heading + ": the section above borrows nothing from under it")
        self.assertEqual(janitor.build_checks(f"## check: log\nno lines\n## check: BAD\n{whole}"), {}, "the lines under a heading that names no check are nobody's")
        self.assertEqual(list(janitor.build_checks(f"## check: BAD\n{whole}## check: log\n{whole}")), ["log"])

    def test_passes_on_a_moved_head_are_counted_across_the_build_issues_that_carried_it(self):
        old = build(checks=(("log", 7, "fffffff", BOX),))
        other = dict(old, number=4, title="Build 404700 (fffffff)")
        there = dict(result(device="iPad", at=20), url="https://github.com/samdu/topo-link/issues/4#issuecomment-20")
        w = janitor.decide_ticks([(old, [result()]), (other, [there])], [boxed("(2)")])
        self.assertEqual([(x["kind"], x["why"]) for x in w], [("report", "moved")], "one respondent on each is the two the box asks for")
        self.assertIn("passed on samdu/topo-link#3 and samdu/topo-link#4 at fffffff", w[0]["text"])
        self.assertEqual(janitor.decide_ticks([(old, [result()]), (other, [dict(there, body=there["body"].replace("pass", "fail"))])], [boxed("(2)")]), [],
                         "a fail on another head says nothing of this one")
        self.assertEqual(janitor.decide_ticks([(old, [result()]), (other, [dict(there, body=result()["body"])])], [boxed("(2)")]), [], "one respondent on two issues is one")

    def test_the_device_of_a_result_is_read_only_from_the_lines_under_its_heading(self):
        """Finding 6: `device:` in what a comment pastes below the blank line names nothing."""
        pasted = result(body="## result: log\nstatus: pass\n\n```\ndevice: iPad\n```\n")
        self.assertEqual([r["who"] for r in janitor.build_results([pasted])], [("samdu", "")])
        self.assertEqual([x["kind"] for x in self.ticks([pasted])], ["report"])
        self.assertEqual([x["kind"] for x in self.ticks([pasted, result(device="iPhone", at=20)])], ["tick"],
                         "it names no device, so its author's whole result for another device than the one pasted replaces it")
        lower = result(body="Here it is.\n\n> ## result: log\n> status: pass\n\ndevice: iPad\n")
        self.assertEqual([r["who"] for r in janitor.build_results([lower])], [("samdu", "")])
        named = result(body="## result: log\n- device: iPad\nstatus: fail\n\ndevice: iPhone\n")
        self.assertEqual([r["who"] for r in janitor.build_results([named])], [("samdu", "ipad")], "the device under the heading is still the one it fails for")
        self.assertEqual([x["kind"] for x in self.ticks([named, result(device="iPhone", at=20)])], ["report"], "and another device's pass does not replace it")
        self.assertEqual([x["kind"] for x in self.ticks([named, result(device="iPad", at=20)])], ["tick"])

    def test_the_only_writes_are_one_prs_description_and_a_comment_on_it(self):
        ok = ["gh", "pr", "edit", "7", "--repo", "samdu/topo", "--body-file", "/tmp/x.md"]
        self.assertTrue(janitor.allowed_pr(ok))
        self.assertTrue(janitor.allowed_pr(["gh", "pr", "comment"] + ok[3:]))
        for bad in (["gh", "pr", "merge"] + ok[3:], ["gh", "pr", "close"] + ok[3:], ["gh", "issue", "edit"] + ok[3:],
                    ok[:5] + ["samdu/topo-link"] + ok[6:], ok[:6] + ["--body", "x"], ok + ["--add-label", "automerge"],
                    ok[:3] + ["7;x"] + ok[4:], ok[:6] + ["--title", "x"]):
            self.assertFalse(janitor.allowed_pr(bad), bad)


class Scripted:
    """`tick_device_box`'s shell, answering its nth read of build issue 3's
    comments with the nth of `comments` (None: closed by then; the last one
    from then on) and recording what is written."""
    dry = False

    def __init__(self, comments, body=None, lands_refused=False):
        self.comments, self.reads, self.wrote, self.lands_refused = comments, 0, [], lands_refused
        self.body = body or boxed()["body"]

    def builds(self):
        return [build()]

    def build_comments(self, number):
        self.reads += 1
        return self.comments[min(self.reads, len(self.comments)) - 1]

    def pr_now(self, number):
        return {"state": "OPEN", "headRefOid": HEAD, "body": self.body, "edits": len(self.wrote)}

    def pr_write(self, verb, number, text):
        self.wrote.append((verb, text))
        if verb == "edit":
            self.body = text
            if self.lands_refused:
                raise RuntimeError("gh pr edit… gave no answer in 120 s")


FAKE = r'''#!/usr/bin/env python3
import json, os, re, sys
tool = os.path.basename(sys.argv[0]); a = sys.argv[1:]
with open(os.environ["FAKE_LOG"], "a") as f: f.write(tool + " " + " ".join(a) + "\n")
S = json.load(open(os.environ["FAKE_SCRIPT"]))
def out(x): print(json.dumps(x) if not isinstance(x, str) else x); sys.exit(0)
# What a write of this pass, or somebody else's beside it, has changed: one PR's
# description with how many times it has been edited, its head and state, and the mailbox's
# comments and closed issues. `meanwhile` is what others do as the janitor's
# nth `pr edit` is on its way: after everything it read, before its write lands.
WORLD = os.environ["FAKE_LOG"] + ".world"
def world():
    return json.load(open(WORLD)) if os.path.exists(WORLD) else {"prs": {}, "comments": {}, "closed": [], "edits": 0}
def keep(w): json.dump(w, open(WORLD, "w"))
def the_pr(w, n):
    if n not in w["prs"]:
        now = S.get("pr_now", {}).get(n) or next(p for p in S["prs"] if str(p["number"]) == n)
        w["prs"][n] = {"state": now.get("state", "OPEN"), "headRefOid": now["headRefOid"], "body": now["body"],
                       "edits": S.get("pr_edits", {}).get(n, 0)}
    return w["prs"][n]
def edited(p, body, w, shown=True):
    p["body"] = body
    if shown: p["edits"] += 1
if tool == "gh":
    limit = int(a[a.index("--limit") + 1]) if "--limit" in a else 10**9
    if a[:2] == ["pr", "list"] and "--state" in a and a[a.index("--state") + 1] == "open":
        if S.get("prs_garbage"): out("<html>rate limited</html>")
        out(S["prs"][:limit])
    if a[:2] == ["pr", "list"] and "--head" in a:
        branch = a[a.index("--head") + 1]
        asked = open(os.environ["FAKE_LOG"]).read().count("--head " + branch)
        if asked > 1 and branch in S.get("history_later", {}): out(S["history_later"][branch][:limit])
        out(S["history"].get(branch, [])[:limit])
    if a[:2] == ["variable", "get"]: out("false")
    if a[:2] == ["api", "graphql"] and "userContentEdits" in a[a.index("-f") + 1]:
        n = next(x.split("=", 1)[1] for x in a if x.startswith("number="))
        if n in S.get("pr_now_error", {}) and world()["edits"] >= S["pr_now_error"][n]: print("HTTP 502", file=sys.stderr); sys.exit(1)
        p = the_pr(world(), n)
        # GitHub's history counts the PR's opening as an entry once there is any edit, and says so.
        out({"data": {"repository": {"pullRequest": {"state": p["state"], "headRefOid": p["headRefOid"], "body": p["body"],
                                                     "includesCreatedEdit": p["edits"] > 0,
                                                     "userContentEdits": {"totalCount": p["edits"] + (1 if p["edits"] else 0)}}}}})
    if a[:2] == ["api", "graphql"]:
        if S.get("issues_error"): print(S["issues_error"], file=sys.stderr); sys.exit(1)
        start = int(a[a.index("-f", 3) + 1].split("=", 1)[1]) if a.count("-f") > 1 else 0
        page = S.get("issues", [])[start:start + 100]
        # GitHub answers `labels(first: N)` with at most N labels and says whether more stand.
        import re; first = int(re.search(r"labels\(first: (\d+)\)", a[a.index("-f") + 1]).group(1))
        def cut(i):
            if not (isinstance(i, dict) and isinstance(i.get("labels"), dict) and isinstance(i["labels"].get("nodes"), list)):
                return i
            ls = i["labels"]["nodes"]
            return dict(i, labels={"nodes": ls[:first], "pageInfo": {"hasNextPage": len(ls) > first}})
        page = [cut(i) for i in page]
        more = start + 100 < len(S.get("issues", []))
        out({"data": {"repository": {"issues": {"pageInfo": {"hasNextPage": more, "endCursor": str(start + 100) if more else None},
                                                "nodes": page}}}})
    if a[:2] == ["api", "--allow-escape-sequences"] and a[2].endswith("/logs"):
        if S.get("codex_log_error"): print(S["codex_log_error"], file=sys.stderr); sys.exit(1)
        out(S.get("codex_log", ""))
    if a[0] == "api" and "/runs?head_sha=" in a[1]:
        head = a[1].split("head_sha=")[1].split("&")[0]
        if head in S.get("runs_error", {}): print(S["runs_error"][head], file=sys.stderr); sys.exit(1)
        out([dict({k: v for k, v in r.items() if k != "pull_requests"}, prs=[p["number"] for p in r.get("pull_requests", [])]) for r in S["runs"].get(head, [])])
    def page(path, items):
        # One page as the pool's reads ask for it; pool_full says that endpoint's page came back full,
        # and pool_total gives a total_count beside it, which the janitor does not read.
        out({"n": 100 if path.split(":")[0] in S.get("pool_full", []) else len(items), "items": items,
             "total": S.get("pool_total", {}).get(path, len(items))})
    if a[0] == "api" and "/actions/runs?status=" in a[1]:
        status = a[1].split("status=")[1].split("&")[0]
        page(f"runs:{status}", S.get("pool_runs", {}).get(status, []))
    if a[0] == "api" and "/actions/runners?" in a[1]: page("runners", S.get("pool_runners", []))
    if a[0] == "api" and "/jobs?" in a[1] and a[1].split("/runs/")[1].split("/")[0] in S.get("pool_jobs", {}):
        page("jobs", S["pool_jobs"][a[1].split("/runs/")[1].split("/")[0]])
    if a[0] == "api" and "/compare/main..." in a[1]:
        if S.get("files_error"): print(S["files_error"], file=sys.stderr); sys.exit(1)
        # The compare's raw file objects, previous_filename only on a rename as GitHub sends it,
        # with the janitor's own --jq applied by jq itself, so the test reads what its query keeps.
        listed = S.get("files", {}).get(a[1].split("...")[1], [{"filename": "Apps/Client/x.swift"}])
        raw = {"behind_by": S.get("behind", {}).get(a[1].split("...")[1].split("?")[0], 0), "files": [dict({"sha": "0" * 40, "status": "renamed" if f.get("previous_filename") else "modified",
                               "additions": 1, "deletions": 0, "changes": 1},
                              **{k: v for k, v in f.items() if v is not None}) for f in listed]}
        import subprocess
        q = subprocess.run(["jq", "-c", a[a.index("--jq") + 1]], input=json.dumps(raw), capture_output=True, text=True)
        if q.returncode: print(q.stderr, file=sys.stderr); sys.exit(1)
        out(q.stdout.strip())
    if a[0] == "api" and "/jobs?" in a[1]: out(S["jobs"])
    if a[0] == "api" and a[1].endswith("/commits/main"): out(S["main"])
    if a[0] == "api" and re.fullmatch(r"repos/samdu/topo/commits/[0-9a-f]+/status\?per_page=100", a[1]):
        got = S.get("statuses", {}).get(a[1].split("/")[4], [])
        out({"n": S.get("statuses_total", {}).get(a[1].split("/")[4], len(got)), "c": got})
    if a[0] == "api" and "/commits/" in a[1]:
        if S.get("parents_error"): print(S["parents_error"], file=sys.stderr); sys.exit(1)
        sha = a[1].rsplit("/", 1)[1]
        out({"parents": S.get("parents", {}).get(sha, []), "committer": S.get("committers", {}).get(sha, "web-flow"), "verified": True})
    if a[:3] == ["api", "-X", "PUT"] and a[3].endswith("/update-branch"):
        if S.get("update_refused"): print(S["update_refused"], file=sys.stderr); sys.exit(1)
        out({"message": "Updating pull request branch.", "url": "https://github.com/samdu/topo/pull/" + a[3].split("/")[-2]})
    if a[0] == "api" and re.fullmatch(r"repos/samdu/topo/pulls/\d+", a[1]):
        if S.get("pr_state_error"): print(S["pr_state_error"], file=sys.stderr); sys.exit(1)
        st = S.get("pr_states", {}).get(a[1].rsplit("/", 1)[1], "OPEN")
        out({"merged": st == "MERGED", "state": "open" if st == "OPEN" else "closed",
             "closed_at": S.get("pr_closed", {}).get(a[1].rsplit("/", 1)[1])})
    if a[:2] == ["pr", "merge"] and S.get("merge_refused"): print(S["merge_refused"], file=sys.stderr); sys.exit(1)
    if a[:2] == ["pr", "merge"] and a[2] in S.get("merge_fails", {}): print(S["merge_fails"][a[2]], file=sys.stderr); sys.exit(1)
    # GitHub's own check of --match-head-commit: a head pushed since the read refuses the merge.
    if a[:2] == ["pr", "merge"] and S.get("head_now") and a[a.index("--match-head-commit") + 1] != S["head_now"]:
        print("GraphQL: Head branch was modified. Review and try the merge again. (mergePullRequest)", file=sys.stderr); sys.exit(1)
    if a[:2] == ["run", "rerun"] and S.get("state_at_rerun"):
        at = open(S["state_at_rerun"]).read() if os.path.exists(S["state_at_rerun"]) else '{"rerun": {}}'
        open(S["state_at_rerun"] + ".at-rerun", "w").write(at)
    if a[:2] == ["run", "rerun"] and S.get("rerun_refused"): print(S["rerun_refused"], file=sys.stderr); sys.exit(1)
    if a[:2] == ["pr", "merge"] or a[:2] == ["run", "rerun"]: sys.exit(0)
    if a[:2] == ["issue", "list"] and a[a.index("--repo") + 1] == "samdu/topo-link":
        if S.get("builds_error"): print(S["builds_error"], file=sys.stderr); sys.exit(1)
        out(S.get("builds", [])[:limit])
    if a[:2] == ["issue", "view"] and a[a.index("--repo") + 1] == "samdu/topo-link":
        if a[2] in S.get("build_comments_error", {}): print(S["build_comments_error"][a[2]], file=sys.stderr); sys.exit(1)
        w = world()
        closed = a[2] in w["closed"] or a[2] in S.get("builds_closed", [])
        out({"state": "CLOSED" if closed else "OPEN", "comments": S.get("build_comments", {}).get(a[2], []) + w["comments"].get(a[2], [])})
    if a[:2] in (["pr", "edit"], ["pr", "comment"]):
        text = open(a[a.index("--body-file") + 1], newline="").read()
        with open(os.environ["FAKE_LOG"] + "." + a[1], "a", newline="") as f: f.write(text + "\n=====\n")
        if a[1] == "edit" and (not S.get("edit_exit") or S.get("edit_lands")):   # a write can land and still answer with a failure
            w = world(); p = the_pr(w, a[2]); w["edits"] += 1
            for m in S.get("meanwhile", []):
                if m.get("edit", 1) != w["edits"]: continue
                if "head" in m: p["headRefOid"] = m["head"]
                if "state" in m: p["state"] = m["state"]
                if "replace" in m: edited(p, p["body"].replace(*m["replace"]), w)
                for issue, c in m.get("comment", {}).items(): w["comments"].setdefault(issue, []).append(c)
                w["closed"] += m.get("close", [])
            edited(p, text, w, shown=not S.get("history_lag"))
            keep(w)
        if a[1] == "edit" and S.get("edit_lands") and world()["edits"] > 1: sys.exit(0)   # only the first write's answer is lost
        sys.exit(S.get(a[1] + "_exit", 0))
    if a[:2] == ["issue", "view"]:
        i = S.get("views", {}).get(a[2])
        if i is None: print("issue not found", file=sys.stderr); sys.exit(1)
        out(i)
    if a[:2] in (["issue", "edit"], ["issue", "close"]):
        if S.get("issue_snapshot"):
            import shutil; shutil.copy(os.environ["JANITOR_STATE"], S["issue_snapshot"])
        sys.exit(S.get("issue_exit", 0))
elif tool == "claude":
    asked = sys.stdin.read()
    with open(os.environ["FAKE_LOG"] + ".asked", "a") as f: f.write(asked + "\n=====\n")
    import re; n = re.match(r"Issue #(\d+)", asked).group(1)
    answer = S.get("answers", {}).get(n)
    if answer is None: print("Not logged in", file=sys.stderr); sys.exit(1)
    if answer == "stderr-only": print("failed while reading: " + asked, file=sys.stderr); sys.exit(1)
    if isinstance(answer, str): out(answer)
    print(json.dumps({"type": "result", "is_error": bool(answer.get("is_error")), "result": answer.get("result", ""), "structured_output": answer.get("object")}))
    sys.exit(answer.get("exit", 0))
elif tool == "git":
    if "log" in a: out(S.get("commits", ""))
    if "worktree" in a and "add" in a and "--detach" in a: os.makedirs(a[a.index("--detach") + 1], exist_ok=True); sys.exit(0)
    if "worktree" in a and "add" in a: sys.exit(0)
    if "fetch" in a and "--quiet" in a and any(x.startswith("+refs/heads/") for x in a): sys.exit(0)
    if "rev-parse" in a and any(x.startswith("refs/remotes/origin/") for x in a):
        out(S.get("origin_branch", {}).get(next(x for x in a if x.startswith("refs/remotes/origin/"))[len("refs/remotes/origin/"):], ""))
    if "rev-parse" in a and "--verify" in a:
        r = S.get("local_branch", {}).get(a[-1][len("refs/heads/"):]); 
        if r: out(r)
        sys.exit(1)
    # `missing` commits are unknown to the checkout until a fetch of one of `fetch_brings` is in the log.
    if "cat-file" in a or "diff" in a:
        log = open(os.environ["FAKE_LOG"]).read()
        fetched = any(f"fetch --quiet origin {h}" in log for h in S.get("fetch_brings", []))
        unknown = set() if fetched else set(S.get("missing", []))
    if "cat-file" in a: sys.exit(1 if a[-1].split("^")[0] in unknown else 0)
    if "diff" in a:
        # Exactly what `git diff -z --name-only` writes: each path ended by a NUL, no newline.
        if unknown & set(a[-2:]): print("fatal: bad object", file=sys.stderr); sys.exit(128)
        built = {v.get("commit") for v in S.get("slots", []) if isinstance(v, dict)}
        built |= {p.get("head") for v in S.get("slots", []) if isinstance(v, dict) for p in v.get("prs", []) if isinstance(p, dict)}
        if a[-2] in built:
            if S.get("slot_unknown"): print("fatal: bad object", file=sys.stderr); sys.exit(128)
            sys.stdout.buffer.write(b"".join(os.fsencode(p) + b"\0" for p in S.get("slot_diff", ["Apps/Client/ChatView.swift"]))); sys.exit(0)
        if S.get("hub_unknown"): print("fatal: bad object", file=sys.stderr); sys.exit(128)
        sys.stdout.write("".join(p + "\0" for p in S.get("hub_changed", "").splitlines())); sys.exit(0)
    if "worktree" in a and "list" in a:
        if S.get("worktrees_fail"): print("fatal: not a git repository", file=sys.stderr); sys.exit(128)
        out(S["worktrees"])
    # The main checkout as this pass sees it: `phase` is "read" up to its is-ancestor
    # call, "recheck" between that and the merge, "merged" after it; `race` is what
    # stands from the recheck on, somebody's change while the pass ran.
    def phase():
        log = open(os.environ["FAKE_LOG"]).read().splitlines()[:-1]
        first = max((i for i, l in enumerate(log) if l.startswith("git -C /r/topo symbolic-ref --short")), default=-1)
        later = log[first + 1:]
        if any("--ff-only" in l for l in later): return "merged"
        return "recheck" if any("--is-ancestor" in l for l in later) else "read"
    topo = "-C" in a and a[a.index("-C") + 1] == "/r/topo"
    def co(key, default):
        ph = phase() if topo else "read"
        if ph == "merged" and key in S.get("after_merge", {}): return S["after_merge"][key]
        if ph != "read" and key in S.get("race", {}): return S["race"][key]
        if ph == "merged" and key == "checkout_head" and not S.get("ff_stuck"): return S.get("checkout_main", S.get("tip", "2222"))
        return S.get(key, default)
    if "status" in a:
        st = co("status", {}).get(a[a.index("-C") + 1], "") if topo else S.get("status", {}).get(a[a.index("-C") + 1], "")
        if "--untracked-files=no" in a: st = "\n".join(l for l in st.splitlines() if not l.startswith(("??", "!!")))
        out(st)
    # A PR's worktree the janitor fast-forwards: `wt` by path gives its branch and
    # its head, `wt_moved` the branch it is on by its own read since the worktree
    # list (somebody switched it under the pass), and its head after a merge is the merge's.
    wpath = a[a.index("-C") + 1] if "-C" in a else None
    if wpath in S.get("wt", {}) and ("symbolic-ref" in a or ("rev-parse" in a and a[-1] == "HEAD")):
        branch, head = S["wt"][wpath]
        log = open(os.environ["FAKE_LOG"]).read().splitlines()[:-1]
        merged = next((l.split()[-1] for l in log if l.startswith(f"git -C {wpath} merge --ff-only")), None)
        if "symbolic-ref" in a: out(f"refs/heads/{S.get('wt_moved', {}).get(wpath, branch)}")
        out(merged or head)
    if "symbolic-ref" in a:
        b = S.get("checkout_branch", "main") if "--short" in a else co("checkout_branch", "main")
        out(b if "--short" in a else (f"refs/heads/{b}" if b else ""))
    if "rev-parse" in a and "origin/main" in a: out(S.get("checkout_main", S.get("tip", "2222")))
    if "rev-parse" in a and topo: out(co("checkout_head", S.get("tip", "2222")))
    if "rev-parse" in a: out(S.get("tip", "2222"))
    if "--is-ancestor" in a: sys.exit(0 if S.get("checkout_ancestor", True) else 1)
    if "--ff-only" in a and S.get("ff_refused"): print("fatal: Not possible to fast-forward, aborting.", file=sys.stderr); sys.exit(128)
    if "--ff-only" in a: sys.exit(0)
    if "update-ref" in a and S.get("ref_moved"): print("cannot lock ref: is at 3333 but expected 2222", file=sys.stderr); sys.exit(1)
    sys.exit(0)
elif tool == "tmux":
    if a[:2] == ["-N", "new-session"] and S.get("tmux_no_server"): print("no server running on /private/tmp/tmux-501/default", file=sys.stderr); sys.exit(1)
    if a[0] == "list-panes":
        if S.get("tmux_stderr"): print(S["tmux_stderr"], file=sys.stderr); sys.exit(1)
        out(S["panes"])
    sys.exit(0)
elif tool == "xcrun" and a[:3] == ["simctl", "list", "devices"]:
    # `simulators_later` is the list from the pass's `simulators_from`th read on (the log holds this one).
    n = open(os.environ["FAKE_LOG"]).read().count("simctl list devices")
    later = "simulators_later" in S and n >= S.get("simulators_from", 3)
    if S.get("shrink") and n >= S.get("simulators_from", 3):
        for path, size in S["shrink"].items(): os.truncate(path, size)   # a run changed the cache meanwhile
    out({"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-27-2": S["simulators_later"] if later else S.get("simulators", [])}})
elif tool == "xcrun" and a[:2] == ["simctl", "shutdown"]:
    if S.get("shutdown_refused"): print("Unable to shutdown device in current state: Booting", file=sys.stderr); sys.exit(149)
    sys.exit(0)
elif tool == "ps" and "lstart=" in a:
    out(S.get("lstart", {}).get(a[-1], ""))
elif tool == "kubectl":
    # topo-pm is running unless a test says otherwise.
    if S.get("kubectl_fails"): print("error: You must be logged in to the server (Unauthorized)", file=sys.stderr); sys.exit(1)
    out("" if S.get("pm_down") else "pod/agent-topo-pm-3-abcde")
elif tool == "ps":
    # `ps_later` is the list from the pass's second read on: a run that began between them.
    second = open(os.environ["FAKE_LOG"]).read().count("ps -axwwo") > 1
    if second and S.get("ps_touch"): open(S["ps_touch"], "w").close()
    out(S["ps_later"] if second and "ps_later" in S else S.get("ps", ""))
elif tool == "curl" and "hub/version.json" in a[-1]:
    # Nothing to release unless a test says what is published: the page names main.
    if S.get("hub_down"): print("curl: (22) The requested URL returned error: 502", file=sys.stderr); sys.exit(22)
    out(S["hub_page"] if "hub_page" in S else json.dumps({"commit": S.get("hub_published", S.get("main", ""))}))
elif tool == "curl":
    if "slots.json" in a[-1]:
        if S.get("slots_down"): print("curl: (22) The requested URL returned error: 502", file=sys.stderr); sys.exit(22)
        out(json.dumps(S.get("slots", [])))
    if S.get("page_down"): print("curl: (22) The requested URL returned error: 502", file=sys.stderr); sys.exit(22)
    out(json.dumps({"commit": S["published"]}))
elif tool == "bash" and a[0].endswith("topo-final-gate.sh"):
    code = S.get("final", {}).get(a[1], 0)
    print({0: "final: fake", 1: "not final: fake"}.get(code, "unread: fake")); sys.exit(code)
elif tool == "bash" and a[0].endswith("topo-suites-gate.sh"):
    code = S.get("gate", {}).get(a[2], 1)
    print({0: "green: fake", 1: "not green: fake"}.get(code, "unread: fake")); sys.exit(code)
elif tool == "bash" and a[0].endswith("hub-release.sh"):
    with open(os.environ["FAKE_LOG"], "a") as f: f.write("hub release cwd=" + os.getcwd() + "\n")
    if S.get("hub_snapshot"):
        import shutil; shutil.copy(os.environ["JANITOR_STATE"], S["hub_snapshot"])
    if S.get("hub_daemon"):
        # What op leaves behind: a process of its own session holding every descriptor it was given.
        import subprocess
        subprocess.Popen(["/bin/sh", "-c", "sleep 20"], start_new_session=True, close_fds=False)
    if S.get("hub_hang"):
        import subprocess, time
        subprocess.Popen(["/bin/sh", "-c", "sleep 30; echo late > " + S["hub_hang"]])
        time.sleep(30)
    print("fake hub release in " + os.getcwd()); sys.exit(S.get("hub_exit", 0))
elif tool == "bash" and a[:3] == ["-s", "--", "status"]:
    out(S.get("lent_status", ""))
elif tool == "bash":
    if S.get("publish_snapshot"):
        import shutil; shutil.copy(os.environ["JANITOR_STATE"], S["publish_snapshot"])
    if S.get("publish_hang"):
        import time; time.sleep(float(S["publish_hang"]))
    print("fake publish: " + " ".join(a)); sys.exit(S.get("publish_exit", 0))
print("unscripted: " + tool + " " + " ".join(a), file=sys.stderr); sys.exit(1)
'''


class ReportTarget(unittest.TestCase):
    """Where a report goes: the PM's session on its host's bridge by
    default, and another session or host by the environment alone."""

    def target(self, **env):
        clean = {k: v for k, v in os.environ.items() if not k.startswith("TOPO_JANITOR_")}
        code = ("import importlib.util, sys; s = importlib.util.spec_from_file_location('j', sys.argv[1]); "
                "m = importlib.util.module_from_spec(s); s.loader.exec_module(m); "
                "print(m.REPORT_TO); print(m.MESH_DELIVER_URL)")
        out = subprocess.run([sys.executable, "-c", code, str(SCRIPT)], env={**clean, **env},
                             capture_output=True, text=True, check=True).stdout.split()
        return tuple(out)

    def test_default_is_topo_pm_through_daphne(self):
        self.assertEqual(self.target(), ("topo-pm", "http://192.168.1.201/mesh/daphne/deliver"))

    def test_session_and_host_are_set_by_the_environment(self):
        self.assertEqual(self.target(TOPO_JANITOR_REPORT_TO="buddy-prime", TOPO_JANITOR_REPORT_HOST="buddy-prime"),
                         ("buddy-prime", "http://192.168.1.201/mesh/buddy-prime/deliver"))


class PmRunning:
    """A shell that says topo-pm is running, for `deliver` called directly."""
    def agent_running(self, name):
        return True


class Bridge(http.server.BaseHTTPRequestHandler):
    """The PM's bridge, as far as /deliver goes: records every body and
    bearer, answers what the test scripted."""
    status = 200
    received = []
    short_body = False   # a 200 with a Content-Length longer than what is sent: IncompleteRead at the client
    hold = None          # a threading.Event: the bridge takes the body, then answers nothing until it is set

    def do_POST(self):
        n = int(self.headers.get("Content-Length") or 0)
        body = json.loads(self.rfile.read(n) or b"{}")
        Bridge.received.append({"path": self.path, "auth": self.headers.get("Authorization"), "body": body})
        if Bridge.hold is not None:
            Bridge.hold.wait(30)
        self.send_response(Bridge.status)
        self.send_header("Content-Type", "application/json")
        answer = json.dumps({"status": "delivered" if Bridge.status == 200 else "no"}).encode()
        if Bridge.short_body:
            self.send_header("Content-Length", str(len(answer) + 500))
            self.end_headers()
            self.wfile.write(answer)
            self.wfile.flush()
            self.close_connection = True
            return
        self.end_headers()
        self.wfile.write(answer)

    def log_message(self, *a):
        pass


class LoopbackHTTPServer(http.server.HTTPServer):
    """An HTTPServer named by the address it is bound to. The stock server_bind
    asks socket.getfqdn for its name, a reverse lookup that on macOS likely goes
    through mDNS and raises the local-network prompt on the Mac's screen."""

    def server_bind(self):
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = self.server_address[:2]


class Loopback(unittest.TestCase):
    def test_the_bridge_binds_with_no_name_lookup(self):
        from unittest import mock

        def looked_up(*a):
            raise AssertionError(f"a name lookup on bind: {a}")

        with mock.patch.object(socket, "getfqdn", looked_up), mock.patch.object(socket, "gethostbyaddr", looked_up):
            server = LoopbackHTTPServer(("127.0.0.1", 0), Bridge)
        self.addCleanup(server.server_close)
        self.assertEqual(server.server_name, "127.0.0.1")
        self.assertEqual(server.server_port, server.socket.getsockname()[1])
        self.assertNotEqual(server.server_port, 0)

    def test_no_script_builds_a_stock_http_server(self):
        found = subprocess.run(
            ["git", "grep", "-nE", r"(^|[^A-Za-z_])(Threading)?HTTPServer\(|-m +http\.server", "--", "scripts"],
            cwd=os.path.join(HERE, "..", ".."), capture_output=True, text=True,
        )
        self.assertEqual(found.returncode, 1, found.stdout + found.stderr)


class Standstill:
    """Whether a pass has stopped, judged by its calls and not by how long it
    has run: a pass starts some forty processes, and a Mac short of CPU can take
    seconds over each, so its whole time says how busy the Mac is. QUIET is the
    longest a pass may go without a call; CALLS is far past what any pass makes,
    for one that calls for ever."""
    QUIET, CALLS = 60, 1000

    def __init__(self):
        self.count, self.since = None, None

    def over(self, count):
        """Why a pass of `count` calls made too many, ended or not, or None."""
        return f"made over {self.CALLS} calls" if count > self.CALLS else None

    def look(self, count, now):
        """Why the pass is stuck, having made `count` calls by `now`, or None."""
        if count != self.count:
            self.count, self.since = count, now
        if self.over(count):
            return self.over(count)
        if now - self.since > self.QUIET:
            return f"made no call for {self.QUIET} s"
        return None


class StandstillTests(unittest.TestCase):
    def test_a_slow_pass_that_goes_on_calling_is_not_stuck_and_a_silent_one_is(self):
        stuck = Standstill()
        for n in range(40):   # each call just inside QUIET: far longer than QUIET in all
            self.assertIsNone(stuck.look(n, n * (Standstill.QUIET - 1)))
        last = 39 * (Standstill.QUIET - 1)
        self.assertIsNone(stuck.look(39, last + Standstill.QUIET))
        self.assertIn("made no call for", stuck.look(39, last + Standstill.QUIET + 1))

    def test_a_pass_that_never_makes_a_call_is_stuck(self):
        stuck = Standstill()
        self.assertIsNone(stuck.look(0, 0))
        self.assertIsNone(stuck.look(0, Standstill.QUIET))
        self.assertIn("made no call for", stuck.look(0, Standstill.QUIET + 1))

    def test_a_pass_that_calls_for_ever_is_stuck(self):
        self.assertIsNone(Standstill().look(Standstill.CALLS, 0))
        self.assertIn("made over", Standstill().look(Standstill.CALLS + 1, 0))


class WholePass(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server = LoopbackHTTPServer(("127.0.0.1", 0), Bridge)
        threading.Thread(target=cls.server.serve_forever, daemon=True).start()
        cls.url = f"http://127.0.0.1:{cls.server.server_port}/mesh/daphne/deliver"

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()

    def setUp(self):
        Bridge.status, Bridge.received, Bridge.short_body = 200, [], False
        self.work = tempfile.mkdtemp(prefix="janitor-test")
        self.addCleanup(lambda: subprocess.run(["rm", "-rf", self.work]))
        self.bin = os.path.join(self.work, "bin")
        os.makedirs(self.bin)
        for tool in ("gh", "git", "tmux", "curl", "bash", "claude", "xcrun", "ps", "kubectl"):
            p = os.path.join(self.bin, tool)
            with open(p, "w") as f:
                f.write(FAKE)
            os.chmod(p, stat.S_IRWXU)
        self.log = os.path.join(self.work, "calls.log")
        self.script = os.path.join(self.work, "script.json")
        self.state = os.path.join(self.work, "state.json")
        self.mesh_env = os.path.join(self.work, "mesh-env")
        with open(self.mesh_env, "w") as f:
            f.write("export BRIDGE_PEER_TOKEN=tok-buddybox\n")
        self.wt = os.path.join(self.work, "wt", "topo-old")
        os.makedirs(self.wt)
        # Not a first run: both scopes read before, nothing said yet, and a digest just sent.
        self.seed = {"reported": {}, "seeded": {"prs": True, "issues": True}, "digest_at": datetime.now(timezone.utc).isoformat()}
        with open(self.state, "w") as f:
            json.dump(self.seed, f)
        self.env = dict(os.environ, PATH=self.bin + os.pathsep + os.environ["PATH"], FAKE_LOG=self.log,
                        FAKE_SCRIPT=self.script, HOME=self.work, TOPO_JANITOR_DELIVER_URL=self.url,
                        TOPO_JANITOR_BACKUP_URL=self.url.replace("/mesh/daphne/", "/mesh/buddy-prime/"),
                        TOPO_JANITOR_MESH_ENV=self.mesh_env, JANITOR_STATE=self.state,
                        TOPO_JANITOR_CLAUDE=os.path.join(self.bin, "claude"))

    def run_pass(self, script, extra=(), triage=False, kill_after=None):
        """One pass; `calls` is what this pass ran, not every pass so far. The
        triage step is left out unless a test asks for it."""
        if not triage and "--triage" not in extra:
            extra = [*extra, "--no-triage"]
        with open(self.script, "w") as f:
            json.dump(script, f)
        if os.path.exists(self.log + ".world"):
            os.remove(self.log + ".world")
        before = self.calls()
        argv = [sys.executable, SCRIPT, "--state", self.state, "--checkout", "/r/topo", "--verbose", *extra]
        child = subprocess.Popen(argv, env=self.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        done = None
        if kill_after is not None:   # the pass is sent `signal` once its log shows `marker`
            marker, sig = kill_after
            done = self.followed(child, len(before), lambda calls: marker in calls)
            if done is None:
                child.send_signal(sig)
        out, err = done or self.followed(child, len(before))
        return subprocess.CompletedProcess(argv, child.returncode, out, err), self.calls()[len(before):]

    def followed(self, child, before=0, until=None, stuck=None):
        """What the pass wrote, once it has ended, or None as soon as `until` holds
        of its calls. A pass at a `Standstill` fails with where it stood, and none
        is left running by a failure."""
        stuck = stuck or Standstill()
        try:
            while True:
                try:
                    done = child.communicate(timeout=0.1)
                except subprocess.TimeoutExpired:
                    done = None
                calls = self.calls()[before:]
                count = calls.count("\n")
                why = stuck.over(count) if done else stuck.look(count, time.monotonic())
                if why:
                    child.kill()
                    try:   # what it had written; a process it left can hold the pipe open
                        said = (done or child.communicate(timeout=1))[1]
                    except subprocess.TimeoutExpired as ex:
                        said = (ex.stderr or b"").decode(errors="replace")
                    self.fail(f"the pass {why}\nits last calls:\n{calls[-1500:]}\nits stderr:\n{said[-1500:]}")
                if done:
                    return done
                if until is not None and until(calls):
                    return None
        except BaseException:
            child.kill()
            child.wait()
            child.stdout.close()
            child.stderr.close()
            raise

    def test_a_stuck_pass_is_killed_and_says_where_it_stood(self):
        class Now(Standstill):
            def look(self, count, now):
                return "is stuck" if count else None
        code = ("import sys, time; print('waiting on it', file=sys.stderr, flush=True); "
                "open(sys.argv[1], 'a').write('gh the last call\\n'); time.sleep(600)")
        child = subprocess.Popen([sys.executable, "-c", code, self.log], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        self.addCleanup(child.kill)
        with self.assertRaises(AssertionError) as failed:
            self.followed(child, 0, stuck=Now())
        self.assertIn("the pass is stuck", str(failed.exception))
        self.assertIn("gh the last call", str(failed.exception))
        self.assertIn("waiting on it", str(failed.exception))
        self.assertIsNotNone(child.returncode)

    def test_too_many_calls_fail_a_pass_that_has_ended_or_shown_what_was_waited_for(self):
        class Few(Standstill):
            CALLS = 3
        code = "import sys, time; open(sys.argv[1], 'a').write('gh a call\\n' * 4); time.sleep(float(sys.argv[2]))"
        for sleep, until in (("0", None), ("600", lambda calls: "gh a call" in calls)):
            if os.path.exists(self.log):
                os.remove(self.log)
            child = subprocess.Popen([sys.executable, "-c", code, self.log, sleep], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            self.addCleanup(child.kill)
            if until is None:
                child.wait()   # ended before it is first looked at
            with self.assertRaisesRegex(AssertionError, "made over 3 calls"):
                self.followed(child, until=until, stuck=Few())

    def state_file(self):
        with open(self.state) as f:
            return json.load(f)

    def undelivered(self):
        return [l for m in self.state_file().get("undelivered", []) for l in m["lines"]]

    def calls(self):
        if not os.path.exists(self.log):
            return ""
        with open(self.log) as f:
            return f.read()

    def scripted(self, **kw):
        s = {"prs": [pr()], "runs": {HEAD: [run()]}, "jobs": jobs(test="success", reviewer_ran="success"),
             "main": LONG_MAIN, "published": "def5678",
             "worktrees": "worktree /r/topo\nHEAD 1111\nbranch refs/heads/main\n\n"
                          f"worktree {self.wt}\nHEAD 2222\nbranch refs/heads/buddy/old\n\n",
             "history": {"buddy/old": [{"number": 5, "state": "MERGED", "mergedAt": ago(timedelta(hours=30)), "headRefOid": "2222"}]},
             "panes": f"topo-old\t{self.wt}/sub\ntopo-old\t{self.wt}\nother\t/elsewhere\ntopo-older\t{self.wt}-2"}
        s.update(kw)
        return s

    def sequenced(self, **kw):
        """#7 and #8, both ready and green at heads that contain main."""
        head8 = "8888aaaa" + "0" * 32
        prs = [pr(), pr(number=8, headRefName="buddy/y", headRefOid=head8)]
        runs = {HEAD: [run()], head8: [run(number=8)]}
        return head8, self.scripted(prs=prs, runs=runs, **kw)

    def test_a_lent_mac_that_refuses_is_said_while_a_run_waits_and_forgotten_once_mended(self):
        Bridge.received = []
        queue = os.path.join(self.work, "Library", "Caches", "topo-validate", "queue")
        os.makedirs(queue)
        refusing = "flat-boi: held awake for 4 h 3 min more, 1 at once; unlocked, its lid open; and its --check refuses: 7 GB available"
        with open(os.path.join(queue, "0000115566770913-0096103"), "w") as f:
            f.write(f"{os.getpid()}\nMon Dec  7 04:15:43 2026\nbuddy/x e71c753\ntopo_ui\n")
        # The ticket's pid now belongs to a process begun at another time: a pid reused, no run.
        p, calls = self.run_pass(self.scripted(lent_status=refusing, lstart={str(os.getpid()): "Tue Dec  8 10:00:00 2026"}))
        self.assertNotIn("bash -s -- status", calls)
        # Begun when the ticket says: a run waiting.
        p, calls = self.run_pass(self.scripted(lent_status=refusing + "\nthicc-boi: not held awake",
                                               lstart={str(os.getpid()): "Mon Dec  7 04:15:43 2026"}))
        self.assertIn("bash -s -- status", calls)
        said = "\n".join(m["body"]["text"] for m in Bridge.received) + "\n".join(self.undelivered())
        self.assertIn("flat-boi is lent to validation and takes no suite while runs wait on buddybox", said)
        self.assertNotIn("thicc-boi is lent", said)
        self.assertIn("lent:flat-boi", self.state_file()["fired"])
        # Mended: the key goes, so a refusal later is said at once.
        p, calls = self.run_pass(self.scripted(lent_status="flat-boi: held awake for 4 h 0 min more, 1 at once; unlocked, its lid open"))
        self.assertNotIn("lent:flat-boi", self.state_file()["fired"])
        # Nobody waiting: the Macs are not asked.
        os.remove(os.path.join(queue, "0000115566770913-0096103"))
        p, calls = self.run_pass(self.scripted(lent_status=refusing))
        self.assertNotIn("bash -s -- status", calls)

    def lent_line(self, run_waits, status):
        """One pass with a run waiting or none, and whether it said flat-boi takes no suite."""
        Bridge.received = []
        queue = os.path.join(self.work, "Library", "Caches", "topo-validate", "queue")
        os.makedirs(queue, exist_ok=True)
        ticket = os.path.join(queue, "0000115566770913-0096103")
        if run_waits:
            with open(ticket, "w") as f:
                f.write(f"{os.getpid()}\nMon Dec  7 04:15:43 2026\nbuddy/x e71c753\ntopo_ui\n")
        elif os.path.exists(ticket):
            os.remove(ticket)
        p, calls = self.run_pass(self.scripted(lent_status=status, lstart={str(os.getpid()): "Mon Dec  7 04:15:43 2026"}))
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual("bash -s -- status" in calls, run_waits)
        said = "\n".join([m["body"]["text"] for m in Bridge.received] + self.undelivered())
        return "flat-boi is lent to validation" in said

    def test_a_lent_mac_said_once_is_silent_when_a_run_waits_again_after_an_idle_pass(self):
        locked = "flat-boi: " + Lent.LOCKED
        self.assertTrue(self.lent_line(True, locked))
        self.assertFalse(self.lent_line(False, locked))
        self.assertIn("lent:flat-boi", self.state_file()["fired"])
        self.assertFalse(self.lent_line(True, locked))
        # The REPEAT still ends the silence.
        state = self.state_file()
        state["fired"]["lent:flat-boi"] = ago(janitor.REPEAT + timedelta(minutes=1))
        with open(self.state, "w") as f:
            json.dump(state, f)
        self.assertTrue(self.lent_line(True, locked))

    def test_a_locked_lent_mac_said_once_is_silent_after_running_a_suite_its_lock_does_not_stop(self):
        locked = "flat-boi: " + Lent.LOCKED
        self.assertTrue(self.lent_line(True, locked))
        self.assertFalse(self.lent_line(True, locked + "; running a validation's suite now"))
        self.assertFalse(self.lent_line(True, locked))
        # Seen unlocked and idle, it is forgotten, and a lock after that is said at once.
        self.assertFalse(self.lent_line(True, "flat-boi: " + Lent.HELD + "unlocked, its lid open"))
        self.assertTrue(self.lent_line(True, locked))

    def test_a_lent_mac_not_reached_is_said_once_across_an_idle_pass_which_restarts_the_two_passes(self):
        gone = "flat-boi: not reached"
        self.assertFalse(self.lent_line(True, gone))
        self.assertFalse(self.lent_line(False, gone))
        self.assertNotIn("lent:unreached:flat-boi", self.state_file()["fired"])
        self.assertFalse(self.lent_line(True, gone), "the first of two passes running again")
        self.assertTrue(self.lent_line(True, gone))
        self.assertFalse(self.lent_line(False, gone))
        self.assertFalse(self.lent_line(True, gone))
        self.assertFalse(self.lent_line(True, gone), "said already, inside the REPEAT")

    def test_two_green_prs_merge_in_sequence_the_second_updated_and_revalidated_first(self):
        head8, s = self.sequenced()
        merged8 = "8888bbbb" + "0" * 32
        wt8 = os.path.join(self.work, "wt", "topo-y")
        # Pass 1: both green, both contain main. #7 merges; #8 does not, since
        # main has moved under it: it is brought up to date at its head.
        p, calls = self.run_pass(s)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn(f"gh pr merge 7 --repo samdu/topo --squash --delete-branch --admin --match-head-commit {HEAD}", calls)
        self.assertNotIn("gh pr merge 8", calls)
        self.assertIn(f"gh api -X PUT repos/samdu/topo/pulls/8/update-branch -f expected_head_sha={head8}", calls)
        self.assertLess(calls.index("gh pr merge 7"), calls.index("update-branch"))
        text = Bridge.received[-1]["body"]["text"]
        self.assertIn("merged #7", text)
        self.assertIn("brought #8 (buddy/y) up to date with main after #7 merged", text)
        self.assertEqual(self.state_file()["updating"]["8"]["from"], head8)

        # Pass 2: GitHub's merge of main is #8's head, its run under way. It is
        # not merged; its revalidation starts from the engineer's clean worktree.
        s = self.scripted(prs=[pr(number=8, headRefName="buddy/y", headRefOid=merged8)],
                          runs={merged8: [run(status="in_progress", conclusion=None, number=8)]},
                          parents={merged8: [head8, LONG_MAIN]}, origin_branch={"buddy/y": merged8},
                          wt={wt8: ("buddy/y", head8)},
                          worktrees=f"worktree /r/topo\nHEAD 1111\nbranch refs/heads/main\n\n"
                                    f"worktree {wt8}\nHEAD {head8}\nbranch refs/heads/buddy/y\n\n")
        p, calls = self.run_pass(s)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertNotIn("gh pr merge", calls)
        self.assertNotIn("update-branch", calls)
        self.assertIn(f"git -C {wt8} merge --ff-only --no-overwrite-ignore --quiet {merged8}", calls)
        self.assertLess(calls.index(f"git -C {wt8} symbolic-ref -q HEAD"), calls.index(f"git -C {wt8} merge --ff-only"))
        self.assertIn(f"git -C {wt8} rev-parse HEAD", calls[calls.index(f"git -C {wt8} merge --ff-only"):], "the result read after")
        self.assertIn(f"tmux -N new-session -d -s topo-revalidate-8 -c {wt8} scripts/validate-and-push.sh --no-push", calls)
        self.assertIn("revalidating #8 (buddy/y) at 8888bbb", Bridge.received[-1]["body"]["text"])
        self.assertEqual(self.state_file()["updating"]["8"]["revalidate"], merged8)

        # Pass 3: the revalidation still runs, `test` red meanwhile: nothing merges, nothing starts again.
        s.update(runs={merged8: [run("failure", number=8)]},
                 jobs=jobs(select="success", test="failure", review_cap="success", codex="skipped",
                           post_feedback="skipped", reviewer_ran="failure", review_gate="failure"),
                 panes=s["panes"] + f"\ntopo-revalidate-8\t{wt8}")
        p, calls = self.run_pass(s)
        self.assertNotIn("gh pr merge", calls)
        self.assertNotIn("new-session", calls)
        self.assertNotIn("run rerun", calls, "a red test is never rerun")
        said = Bridge.received[-1]["body"]["text"] if Bridge.received else ""
        self.assertNotIn("the reviewer blocked", said)
        self.assertNotIn("nothing has moved", said)

        # Pass 4: the session is gone and the new head's run is green: #8 merges at it.
        s.update(runs={merged8: [run(number=8)]}, jobs=jobs(test="success", reviewer_ran="success"), panes="")
        p, calls = self.run_pass(s)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn(f"gh pr merge 8 --repo samdu/topo --squash --delete-branch --admin --match-head-commit {merged8}", calls)
        self.assertNotIn("new-session", calls)

    def test_a_green_pr_behind_main_is_updated_once_and_a_refusal_is_said_once(self):
        s = self.scripted(behind={HEAD: 3}, update_refused="HTTP 422: merge conflict between base and head")
        p, calls = self.run_pass(s)
        self.assertNotIn("gh pr merge", calls)
        self.assertIn(f"pulls/7/update-branch -f expected_head_sha={HEAD}", calls)
        self.assertIn("GitHub refused to bring abc1234 up to date", Bridge.received[-1]["body"]["text"])
        p, calls = self.run_pass(s)
        self.assertNotIn("update-branch", calls, "a refused head is not asked again")
        self.assertNotIn("gh pr merge", calls)

    def test_a_failed_merge_that_github_made_anyway_ends_the_pass_merges(self):
        head8, s = self.sequenced(merge_fails={"7": "failed to delete remote branch buddy/x: HTTP 502"},
                                  pr_states={"7": "MERGED"})
        p, calls = self.run_pass(s)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("gh pr merge 7 ", calls)
        self.assertNotIn("gh pr merge 8", calls, "one merge a pass, even one gh called failed")
        self.assertIn("pulls/8/update-branch", calls)

    def test_a_failed_merge_whose_outcome_is_unread_merges_nothing_else(self):
        head8, s = self.sequenced(merge_fails={"7": "timed out"}, pr_state_error="HTTP 502")
        p, calls = self.run_pass(s)
        self.assertNotIn("gh pr merge 8", calls)
        self.assertNotIn("update-branch", calls)
        self.assertIn("whether it merged could not be read", Bridge.received[-1]["body"]["text"])

    def test_a_refused_merge_still_open_gives_the_next_its_turn(self):
        head8, s = self.sequenced(merge_fails={"7": "GraphQL: Required status check is failing"})
        p, calls = self.run_pass(s)
        self.assertIn("gh pr merge 8 ", calls)

    def test_an_update_that_failed_short_of_a_422_is_asked_again_and_then_left(self):
        s = self.scripted(behind={HEAD: 3}, update_refused="HTTP 502: Bad Gateway")
        p, calls = self.run_pass(s)
        self.assertIn("pulls/7/update-branch", calls)
        self.assertNotIn("refused", self.state_file()["updating"]["7"])
        self.assertNotIn("GitHub refused", Bridge.received[-1]["body"]["text"] if Bridge.received else "")
        for tries in (2, 3):
            # GRACE later the head has not moved: it is asked again.
            st = self.state_file(); st["updating"]["7"]["at"] = ago(timedelta(hours=1))
            with open(self.state, "w") as f:
                json.dump(st, f)
            p, calls = self.run_pass(s)
            self.assertIn("pulls/7/update-branch", calls, f"try {tries}")
            self.assertEqual(self.state_file()["updating"]["7"]["tries"], tries)
        st = self.state_file(); st["updating"]["7"]["at"] = ago(timedelta(hours=1))
        with open(self.state, "w") as f:
            json.dump(st, f)
        p, calls = self.run_pass(s)
        self.assertNotIn("update-branch", calls, "three asks of one head, then it is left")
        self.assertIn("asked 3 times", Bridge.received[-1]["body"]["text"])

    def test_an_engineers_own_merge_of_main_after_an_update_is_theirs(self):
        mine = "7777dddd" + "0" * 32
        state = dict(self.seed, updating={"7": {"from": HEAD, "at": ago(timedelta(minutes=20))}})
        with open(self.state, "w") as f:
            json.dump(state, f)
        s = self.scripted(prs=[pr(headRefOid=mine)], runs={mine: [run(status="in_progress", conclusion=None)]},
                          parents={mine: [HEAD, LONG_MAIN]}, committers={mine: "samdu"}, origin_branch={"buddy/x": mine})
        p, calls = self.run_pass(s)
        self.assertNotIn("new-session", calls)
        self.assertEqual(self.state_file()["updating"]["7"]["revalidate"], "")

    def test_a_revalidation_past_its_limit_no_longer_holds_the_line(self):
        merged, head8 = "7777bbbb" + "0" * 32, "8888aaaa" + "0" * 32
        state = dict(self.seed, updating={"7": {"from": HEAD, "at": ago(timedelta(hours=8)), "revalidate": merged, "launched": True,
                                                "revalidated_at": ago(timedelta(hours=7))}})
        with open(self.state, "w") as f:
            json.dump(state, f)
        s = self.scripted(prs=[pr(headRefOid=merged), pr(number=8, headRefName="buddy/y", headRefOid=head8)],
                          runs={merged: [run(status="in_progress", conclusion=None)], head8: [run(number=8)]},
                          behind={head8: 1}, panes=f"topo-revalidate-7\t{self.wt}")
        p, calls = self.run_pass(s)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("pulls/8/update-branch", calls)
        self.assertIn("has not finished", Bridge.received[-1]["body"]["text"])

    def test_only_the_pr_next_in_line_is_updated_and_the_rest_wait_for_its_revalidation(self):
        head8, s = self.sequenced()
        s["behind"] = {HEAD: 1, head8: 1}
        p, calls = self.run_pass(s)
        self.assertIn("pulls/7/update-branch", calls)
        self.assertNotIn("pulls/8/update-branch", calls)
        # #7's update has not landed yet: #8 waits behind it.
        p, calls = self.run_pass(s)
        self.assertNotIn("update-branch", calls)
        self.assertNotIn("gh pr merge", calls)

    def test_a_list_not_read_whole_updates_nothing(self):
        s = self.scripted(behind={HEAD: 1}, prs=[pr(), pr(number=8, headRefOid="8" * 40)],
                          runs={HEAD: [run()]})
        # #8's runs answer a rate limit, which ends the read of the list.
        s["runs_error"] = {"8" * 40: "API rate limit exceeded"}
        p, calls = self.run_pass(s)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertNotIn("update-branch", calls)

    def test_a_revalidated_head_is_no_stale_dev_build(self):
        merged = "7777bbbb" + "0" * 32
        state = dict(self.seed, updating={"7": {"from": HEAD, "at": ago(timedelta(minutes=40)), "revalidate": merged, "merge": merged, "launched": True}})
        with open(self.state, "w") as f:
            json.dump(state, f)
        s = self.scripted(prs=[pr(headRefOid=merged)], runs={merged: [run(status="in_progress", conclusion=None)]},
                          slots=[{"slot": "pr-7", "commit": HEAD[:7]}], final={"7": 0}, gate={merged: 0}, panes="")
        p, calls = self.run_pass(s)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertNotIn("never recut", "".join(m["body"]["text"] for m in Bridge.received))

    def test_a_revalidation_that_cannot_start_is_said_and_holds_nothing(self):
        merged = "7777bbbb" + "0" * 32
        state = dict(self.seed, updating={"7": {"from": HEAD, "at": ago(timedelta(minutes=20))}})
        with open(self.state, "w") as f:
            json.dump(state, f)
        s = self.scripted(prs=[pr(headRefOid=merged)], runs={merged: [run(status="in_progress", conclusion=None)]},
                          parents={merged: [HEAD, LONG_MAIN]}, origin_branch={"buddy/x": merged},
                          worktrees=f"worktree /r/topo\nHEAD 1111\nbranch refs/heads/main\n\n"
                                    f"worktree {self.wt}\nHEAD {HEAD}\nbranch refs/heads/buddy/x\n\n",
                          status={self.wt: " M Apps/x.swift"})
        p, calls = self.run_pass(s)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertNotIn("new-session", calls)
        self.assertNotIn("--ff-only", calls)
        self.assertIn("its revalidation could not start", Bridge.received[-1]["body"]["text"])
        self.assertIn("has uncommitted changes", Bridge.received[-1]["body"]["text"])

    def updated(self, **kw):
        """#7 updated 20 minutes ago from HEAD to `merged`, its run under way."""
        merged = "7777bbbb" + "0" * 32
        state = dict(self.seed, updating={"7": {"from": HEAD, "at": ago(timedelta(minutes=20))}})
        with open(self.state, "w") as f:
            json.dump(state, f)
        base = dict(prs=[pr(headRefOid=merged)], runs={merged: [run(status="in_progress", conclusion=None)]},
                    parents={merged: [HEAD, LONG_MAIN]}, origin_branch={"buddy/x": merged},
                    worktrees=f"worktree /r/topo\nHEAD 1111\nbranch refs/heads/main\n\n"
                              f"worktree {self.wt}\nHEAD {HEAD}\nbranch refs/heads/buddy/x\n\n",
                    wt={self.wt: ("buddy/x", HEAD)})
        base.update(kw)
        return merged, self.scripted(**base)

    def test_a_worktree_switched_under_the_pass_is_not_fast_forwarded(self):
        merged, s = self.updated(wt_moved={self.wt: "buddy/other"})
        p, calls = self.run_pass(s)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertNotIn("--ff-only", calls)
        self.assertNotIn("new-session", calls)
        self.assertIn("it moved under the pass (now refs/heads/buddy/other", Bridge.received[-1]["body"]["text"])

    def test_a_worktree_at_another_head_is_refused(self):
        merged, s = self.updated(worktrees=f"worktree /r/topo\nHEAD 1111\nbranch refs/heads/main\n\n"
                                           f"worktree {self.wt}\nHEAD {'9' * 40}\nbranch refs/heads/buddy/x\n\n")
        p, calls = self.run_pass(s)
        self.assertNotIn("new-session", calls)
        self.assertIn("not the head before the update", Bridge.received[-1]["body"]["text"])

    def test_a_local_branch_ahead_of_origin_gets_no_worktree(self):
        merged, s = self.updated(worktrees="worktree /r/topo\nHEAD 1111\nbranch refs/heads/main\n\n",
                                 local_branch={"buddy/x": "9" * 40}, checkout_ancestor=False)
        p, calls = self.run_pass(s)
        self.assertNotIn("worktree add", calls)
        self.assertNotIn("new-session", calls)
        self.assertIn("has commits origin's lacks", Bridge.received[-1]["body"]["text"])

    def test_no_tmux_server_is_said_and_holds_nothing(self):
        head8 = "8888aaaa" + "0" * 32
        merged, s = self.updated(tmux_no_server=True)
        s["prs"].append(pr(number=8, headRefName="buddy/y", headRefOid=head8))
        s["runs"][head8] = [run(number=8)]
        s["behind"] = {head8: 1}
        p, calls = self.run_pass(s)
        self.assertIn("its revalidation could not start", Bridge.received[-1]["body"]["text"])
        self.assertIn("no server running", Bridge.received[-1]["body"]["text"])
        self.assertEqual(self.state_file()["updating"]["7"]["revalidate"], "")
        self.assertIn("pulls/8/update-branch", calls, "a revalidation that never started holds nobody")
        # A second pass: #7's run still under way, and nothing waits on it.
        p, calls = self.run_pass(s)
        self.assertNotIn("new-session", calls)

    def test_a_merge_whose_revalidation_never_started_is_no_stale_build(self):
        # Built at HEAD; the janitor merged main into it; the revalidation could not start.
        merged, s = self.updated(tmux_no_server=True)
        self.run_pass(s)
        self.assertEqual(self.state_file()["updating"]["7"]["merge"], merged)
        # Validated by hand since, green and final, waiting on an admin merge.
        s.update(runs={merged: [run()]}, slots=[{"slot": "pr-7", "commit": HEAD[:7]}], final={"7": 0}, gate={merged: 0},
                 files={merged: [{"filename": ".github/workflows/pr-validate.yaml"}]})
        Bridge.received.clear()
        p, calls = self.run_pass(s)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertNotIn("never recut", "".join(m["body"]["text"] for m in Bridge.received))

    def unlaunched(self, **kw):
        """#7's revalidation recorded, and the pass that recorded it stopped
        before `launched`; #8 green and behind, waiting its turn."""
        merged, head8 = "7777bbbb" + "0" * 32, "8888aaaa" + "0" * 32
        # Recorded now by the janitor's clock, inside every limit.
        at = datetime.now(timezone.utc) - timedelta(minutes=5)
        state = dict(self.seed, updating={"7": {"from": HEAD, "at": at.isoformat(), "revalidate": merged,
                                                "merge": merged, "revalidated_at": at.isoformat()}})
        with open(self.state, "w") as f:
            json.dump(state, f)
        base = dict(prs=[pr(headRefOid=merged), pr(number=8, headRefName="buddy/y", headRefOid=head8)],
                    runs={merged: [run(status="in_progress", conclusion=None)], head8: [run(number=8)]},
                    behind={head8: 1}, panes="")
        base.update(kw)
        return merged, self.scripted(**base)

    def test_a_revalidation_recorded_but_never_launched_is_said_and_holds_nothing(self):
        merged, s = self.unlaunched()
        p, calls = self.run_pass(s)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("its revalidation never started", Bridge.received[-1]["body"]["text"])
        self.assertEqual(self.state_file()["updating"]["7"]["revalidate"], "")
        self.assertIn("pulls/8/update-branch", calls, "it holds nobody")
        Bridge.received.clear()
        p, calls = self.run_pass(s)
        self.assertNotIn("never started", "".join(m["body"]["text"] for m in Bridge.received), "said once")

    def test_an_unlaunched_revalidation_is_not_judged_while_tmux_cannot_be_listed(self):
        merged, s = self.unlaunched(tmux_stderr="error connecting to /private/tmp/tmux-501/default (Permission denied)")
        p, calls = self.run_pass(s)
        self.assertNotIn("never started", "".join(m["body"]["text"] for m in Bridge.received))
        self.assertEqual(self.state_file()["updating"]["7"]["revalidate"], merged)
        self.assertNotIn("update-branch", calls)

    def test_an_unlaunched_revalidation_whose_session_stands_holds_the_line(self):
        merged, s = self.unlaunched(panes=f"topo-revalidate-7\t{self.wt}")
        p, calls = self.run_pass(s)
        self.assertNotIn("never started", "".join(m["body"]["text"] for m in Bridge.received))
        self.assertNotIn("update-branch", calls)

    def test_an_unlaunched_revalidation_whose_log_was_made_is_no_lost_start(self):
        merged, s = self.unlaunched()
        logs = os.path.join(self.work, "Library", "Logs", "topo-revalidate")
        os.makedirs(logs, exist_ok=True)
        open(os.path.join(logs, f"7-{merged[:7]}.log"), "w").close()
        p, calls = self.run_pass(s)
        self.assertNotIn("never started", "".join(m["body"]["text"] for m in Bridge.received))
        self.assertEqual(self.state_file()["updating"]["7"]["revalidate"], merged)

    def test_a_launched_revalidation_is_marked_and_its_end_is_no_lost_start(self):
        merged, s = self.updated()
        self.run_pass(s)
        self.assertTrue(self.state_file()["updating"]["7"]["launched"])
        Bridge.received.clear()
        s.update(runs={merged: [run(status="in_progress", conclusion=None)]}, panes="")
        p, calls = self.run_pass(s)
        self.assertNotIn("never started", "".join(m["body"]["text"] for m in Bridge.received))

    def test_a_pr_whose_runs_could_not_be_read_holds_every_update(self):
        head8 = "8888aaaa" + "0" * 32
        merged, s = self.updated()
        s["prs"].append(pr(number=8, headRefName="buddy/y", headRefOid=head8))
        s["runs"][head8] = [run(number=8)]
        s["behind"] = {head8: 1}
        s["runs_error"] = {merged: "HTTP 502: Bad Gateway"}
        p, calls = self.run_pass(s)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertNotIn("update-branch", calls)

    def test_a_finished_revalidation_past_the_limit_is_not_said_stuck(self):
        merged = "7777bbbb" + "0" * 32
        state = dict(self.seed, updating={"7": {"from": HEAD, "at": ago(timedelta(hours=8)), "revalidate": merged, "launched": True,
                                                "revalidated_at": ago(timedelta(hours=7))}})
        with open(self.state, "w") as f:
            json.dump(state, f)
        # Green, and its own validation's, so it waits on an admin merge.
        s = self.scripted(prs=[pr(headRefOid=merged)], runs={merged: [run()]}, panes="",
                          files={merged: [{"filename": ".github/workflows/pr-validate.yaml"}]})
        p, calls = self.run_pass(s)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertNotIn("has not finished", "".join(m["body"]["text"] for m in Bridge.received))

    def test_a_build_of_an_older_head_is_stale_past_the_janitors_merge(self):
        merged, older = "7777bbbb" + "0" * 32, "6666aaaa" + "0" * 32
        state = dict(self.seed, updating={"7": {"from": HEAD, "at": ago(timedelta(minutes=40)), "revalidate": merged, "merge": merged, "launched": True}})
        with open(self.state, "w") as f:
            json.dump(state, f)
        s = self.scripted(prs=[pr(headRefOid=merged)], runs={merged: [run(status="in_progress", conclusion=None)]},
                          slots=[{"slot": "pr-7", "commit": older[:7]}], final={"7": 0}, gate={merged: 0}, panes="")
        p, calls = self.run_pass(s)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("never recut", "".join(m["body"]["text"] for m in Bridge.received))

    def test_a_branch_no_worktree_holds_gets_one_of_its_own(self):
        merged = "7777bbbb" + "0" * 32
        state = dict(self.seed, updating={"7": {"from": HEAD, "at": ago(timedelta(minutes=20))}})
        with open(self.state, "w") as f:
            json.dump(state, f)
        s = self.scripted(prs=[pr(headRefOid=merged)], runs={merged: [run(status="in_progress", conclusion=None)]},
                          parents={merged: [HEAD, LONG_MAIN]}, origin_branch={"buddy/x": merged})
        p, calls = self.run_pass(s)
        path = os.path.join(self.work, "github", ".worktrees", "topo-revalidate-7")
        self.assertIn(f"git -C /r/topo worktree add --quiet -B buddy/x {path} {merged}", calls)
        self.assertIn(f"-s topo-revalidate-7 -c {path} ", calls)

    def test_somebody_elses_push_after_an_update_is_not_revalidated_by_the_janitor(self):
        pushed = "7777cccc" + "0" * 32
        state = dict(self.seed, updating={"7": {"from": HEAD, "at": ago(timedelta(minutes=20))}})
        with open(self.state, "w") as f:
            json.dump(state, f)
        s = self.scripted(prs=[pr(headRefOid=pushed)], runs={pushed: [run(status="in_progress", conclusion=None)]},
                          parents={pushed: ["5555" + "0" * 36]})
        p, calls = self.run_pass(s)
        self.assertNotIn("new-session", calls)
        self.assertEqual(self.state_file()["updating"]["7"]["revalidate"], "")

    def test_a_pass_merges_pinned_to_the_head_sweeps_and_delivers_as_the_host_to_buddy_prime(self):
        p, calls = self.run_pass(self.scripted())
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn(f"gh pr merge 7 --repo samdu/topo --squash --delete-branch --admin --match-head-commit {HEAD}", calls)
        self.assertIn(f"git -C {self.wt} status --porcelain", calls)
        self.assertIn("tmux kill-session -t =topo-old", calls)
        self.assertEqual(calls.count("kill-session"), 1)
        self.assertNotIn("=topo-older", calls)
        self.assertNotIn("=other", calls)
        self.assertIn(f"git -C /r/topo worktree remove {self.wt}", calls)
        self.assertIn("git -C /r/topo update-ref -d refs/heads/buddy/old 2222", calls)
        self.assertNotIn("branch -D", calls)
        self.assertLess(calls.index("kill-session"), calls.index(f"git -C {self.wt} rev-parse HEAD"))
        self.assertLess(calls.index("rev-parse HEAD"), calls.index("worktree remove"))
        self.assertLess(calls.index("worktree remove"), calls.index("update-ref -d"))
        self.assertNotIn("publish-topo", calls)
        self.assertEqual(len(Bridge.received), 1)
        got = Bridge.received[0]
        self.assertEqual(got["auth"], "Bearer tok-buddybox")
        self.assertEqual(got["path"], "/mesh/daphne/deliver")
        self.assertEqual((got["body"]["from"], got["body"]["sender"], got["body"]["to"]), ("buddy-janitor", "topo-janitor", "topo-pm"))
        self.assertTrue(got["body"]["id"])
        self.assertIn("merged #7", got["body"]["text"])
        notice = got["body"]["notice"]
        self.assertEqual(notice["source"], "topo-janitor")
        self.assertNotIn(janitor.NO_REPLY, notice["text"])
        self.assertNotIn("pass at", notice["text"])
        self.assertEqual(notice["text"].splitlines(), got["body"]["text"].splitlines()[1:], "the lines alone, as a list")
        self.assertIn("swept worktree topo-old", got["body"]["text"])
        self.assertIn("killed tmux topo-old", got["body"]["text"])
        self.assertEqual((self.state_file()["pending"], self.undelivered()), ([], []))

    def test_with_topo_pm_not_running_the_report_goes_to_buddy_prime_saying_so(self):
        p, calls = self.run_pass(self.scripted())
        self.assertIn("kubectl get pods -n apps -l agent-pod/name=topo-pm --field-selector=status.phase=Running -o name", calls)
        self.assertEqual(Bridge.received[-1]["body"]["to"], "topo-pm")
        self.assertNotIn("sent to buddy-prime", Bridge.received[-1]["body"]["text"])
        for kw, why in ((dict(pm_down=True), "because topo-pm is not running."),
                        (dict(kubectl_fails=True), "because whether topo-pm is running could not be read (")):
            Bridge.received = []
            with open(self.state, "w") as f:
                json.dump(self.seed, f)
            p, calls = self.run_pass(self.scripted(**kw))
            self.assertEqual(p.returncode, 0, p.stderr)
            self.assertEqual(len(Bridge.received), 1)
            got = Bridge.received[0]
            self.assertEqual((got["path"], got["body"]["to"]), ("/mesh/buddy-prime/deliver", "buddy-prime"))
            self.assertIn(f"- For topo-pm, sent to buddy-prime {why}", got["body"]["text"])
            self.assertTrue(got["body"]["notice"]["text"].startswith(f"- For topo-pm, sent to buddy-prime {why}"))
            self.assertIn("merged #7", got["body"]["text"])
            self.assertEqual(self.undelivered(), [])

    def test_a_report_to_that_is_no_pod_is_sent_to_whatever_kubectl_says(self):
        self.env["TOPO_JANITOR_REPORT_TO"] = "buddy-krista"
        p, calls = self.run_pass(self.scripted(pm_down=True))
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertNotIn("kubectl", calls)
        self.assertEqual(len(Bridge.received), 1)
        got = Bridge.received[0]
        self.assertEqual((got["path"], got["body"]["to"]), ("/mesh/daphne/deliver", "buddy-krista"))
        self.assertNotIn("sent to buddy-prime", got["body"]["text"])

    def test_with_topo_pm_down_queued_reports_and_a_new_one_go_to_buddy_prime_in_order(self):
        seed = dict(self.seed, undelivered=[{"id": "old-1", "at": "2026-12-05T01:00Z", "lines": ["first queued"]},
                                            {"id": "old-2", "at": "2026-12-05T01:15Z", "lines": ["second queued"]}])
        with open(self.state, "w") as f:
            json.dump(seed, f)
        p, calls = self.run_pass(self.scripted(pm_down=True))
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(calls.count("kubectl get pods"), 1, "read once a pass")
        got = Bridge.received
        # Never sent, the queued reports and this pass's are one message, in order, under the oldest's id.
        self.assertEqual([m["path"] for m in got], ["/mesh/buddy-prime/deliver"])
        self.assertEqual([m["body"]["to"] for m in got], ["buddy-prime"])
        self.assertEqual(got[0]["body"]["id"], "old-1")
        text = got[0]["body"]["text"]
        self.assertTrue(text.startswith("[topo-janitor] passes from 2026-12-05T01:00Z to "), text.splitlines()[0])
        self.assertEqual(text.splitlines()[1], "- For topo-pm, sent to buddy-prime because topo-pm is not running.")
        self.assertTrue(got[0]["body"]["notice"]["text"].startswith("- For topo-pm, sent to buddy-prime because topo-pm is not running.\n"))
        self.assertLess(text.index("first queued"), text.index("second queued"))
        self.assertLess(text.index("second queued"), text.index("merged #7"))
        self.assertEqual(self.state_file()["undelivered"], [])

    def test_a_pass_killed_mid_send_retries_the_envelope_it_saved(self):
        Bridge.hold = threading.Event()
        try:
            with open(self.script, "w") as f:
                json.dump(self.scripted(pm_down=True), f)
            argv = [sys.executable, SCRIPT, "--state", self.state, "--checkout", "/r/topo", "--no-triage"]
            child = subprocess.Popen(argv, env=self.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            self.assertIsNone(self.followed(child, until=lambda calls: Bridge.received), "the pass ended before it sent")
            child.kill()
            child.communicate()
        finally:
            Bridge.hold.set()
            Bridge.hold = None
        first = Bridge.received[0]
        self.assertEqual(first["body"]["to"], "buddy-prime")
        queued = self.state_file()["undelivered"]
        self.assertEqual(queued[0]["sent"]["body"], first["body"], "saved before it was posted")
        # topo-pm is back: the retry is the body the killed pass posted, to where it posted it.
        Bridge.received = []
        p, _ = self.run_pass(self.scripted())
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual((Bridge.received[0]["path"], Bridge.received[0]["body"]), (first["path"], first["body"]))
        self.assertEqual(self.state_file()["undelivered"], [])

    def test_a_retry_posts_the_envelope_it_was_first_sent_in(self):
        Bridge.status = 503
        try:
            p, _ = self.run_pass(self.scripted(pm_down=True))
            self.assertEqual(p.returncode, 0, p.stderr)
            first = Bridge.received[-1]
            self.assertEqual(first["body"]["to"], "buddy-prime")
            queued = self.state_file()["undelivered"]
            self.assertEqual([m["id"] for m in queued], [first["body"]["id"]])
            self.assertEqual(queued[0]["sent"]["body"], first["body"])
        finally:
            Bridge.status = 200
        # topo-pm is back: the kept message goes as it was, where it was going;
        # this pass's new lines go to topo-pm.
        Bridge.received = []
        p, _ = self.run_pass(self.scripted())
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(Bridge.received[0]["path"], first["path"])
        self.assertEqual(Bridge.received[0]["body"], first["body"])
        self.assertEqual(len(Bridge.received), 2, "the kept message, then this pass's own")
        new = Bridge.received[1]
        self.assertNotEqual(new["body"]["id"], first["body"]["id"])
        self.assertEqual((new["path"], new["body"]["to"]), ("/mesh/daphne/deliver", "topo-pm"))
        self.assertNotIn("sent to buddy-prime", new["body"]["text"])
        self.assertIn("swept worktree topo-old", new["body"]["text"])
        self.assertEqual(self.state_file()["undelivered"], [])

    def test_an_idle_signed_in_simulator_is_shut_and_one_in_use_is_left(self):
        u = janitor.SIGNED_IN_SIMULATOR
        sims = [{"udid": u, "name": "iPhone 17", "state": "Booted"}, {"udid": "AGENT", "name": "Topo Agent", "state": "Booted"}]
        # The first pass sees the boot; nothing is shut inside SIM_IDLE.
        p, calls = self.run_pass(self.scripted(simulators=sims))
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertNotIn("simctl shutdown", calls)
        st = self.state_file()
        st["simulators"][u] = ago(timedelta(minutes=40))
        with open(self.state, "w") as f:
            json.dump(st, f)
        # In use by a run: left.
        p, calls = self.run_pass(self.scripted(simulators=sims, ps="  12 /opt/homebrew/bin/bash scripts/simulator-run.sh --send hi"))
        self.assertNotIn("simctl shutdown", calls)
        st = self.state_file()
        st["simulators"][u] = ago(timedelta(minutes=40))
        with open(self.state, "w") as f:
            json.dump(st, f)
        # Idle: shut down, under simulator-run.sh's lock, and said.
        p, calls = self.run_pass(self.scripted(simulators=sims, ps="  13 claude --name x scripts/simulator-run.sh"))
        self.assertIn(f"xcrun simctl shutdown {u}", calls)
        self.assertNotIn("simctl shutdown AGENT", calls)
        self.assertTrue(os.path.exists(os.path.join(self.work, "Library", "Caches", "topo-sim", "mutex")))
        self.assertTrue(any(f"shut down simulator iPhone 17 ({u})" in m["body"]["text"] for m in Bridge.received))

    def test_an_audio_lane_fault_across_commits_is_said_once(self):
        for sha, back, when in (("a" * 40, 40, "started"), ("b" * 40, 10, "before")):
            run = os.path.join(self.work, "Library", "Logs", "topo-validate", sha,
                               (datetime.now(timezone.utc) - timedelta(minutes=back)).strftime("%Y%m%dT%H%M%SZ") + "-1")
            os.makedirs(run)
            with open(os.path.join(run, "mac-suite.log"), "w") as f:
                f.write(f'::error::audio lane dead {when} the microphone test: the default output "BlackHole 2ch" is muted, so the fixture plays as silence\n')
        said = lambda: "".join(m["body"]["text"] for m in Bridge.received).count("audio lane: 2 commits' topo_ui met the same lane fault")
        for _ in range(2):
            p, _ = self.run_pass(self.scripted())
            self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(said(), 1, "once, not again inside REPEAT")
        self.assertIn("(aaaaaaa, bbbbbbb)", "".join(m["body"]["text"] for m in Bridge.received))

    def idle_since(self, minutes):
        st = self.state_file()
        st.setdefault("simulators", {})[janitor.SIGNED_IN_SIMULATOR] = ago(timedelta(minutes=minutes))
        with open(self.state, "w") as f:
            json.dump(st, f)

    def booted(self, **kw):
        return self.scripted(simulators=[{"udid": janitor.SIGNED_IN_SIMULATOR, "name": "iPhone 17", "state": "Booted"}], **kw)

    def test_a_refused_shutdown_is_said_once_per_repeat(self):
        said = lambda: "".join(m["body"]["text"] for m in Bridge.received).count(
            f"simulator iPhone 17 ({janitor.SIGNED_IN_SIMULATOR}) would not shut down")
        for _ in range(2):
            self.idle_since(40)
            p, calls = self.run_pass(self.booted(shutdown_refused=True))
            self.assertEqual(p.returncode, 0, p.stderr)
            self.assertIn("simctl shutdown", calls)
        self.assertEqual(said(), 1, "not again inside REPEAT")
        st = self.state_file()
        st["fired"][f"simulator:{janitor.SIGNED_IN_SIMULATOR}"] = ago(janitor.REPEAT + timedelta(hours=1))
        with open(self.state, "w") as f:
            json.dump(st, f)
        self.idle_since(40)
        self.run_pass(self.booted(shutdown_refused=True))
        self.assertEqual(said(), 2, "again once REPEAT is up")

    def test_a_simulator_held_by_its_lock_is_left(self):
        self.idle_since(40)
        simstate = os.path.join(self.work, "Library", "Caches", "topo-sim")
        os.makedirs(simstate)
        import fcntl
        with open(os.path.join(simstate, "mutex"), "w") as held:
            fcntl.flock(held, fcntl.LOCK_EX)
            p, calls = self.run_pass(self.booted())
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertNotIn("simctl shutdown", calls)
        self.assertIn("a run holds its lock", p.stdout + p.stderr)

    def test_a_run_that_begins_after_the_first_read_is_seen_under_the_lock(self):
        self.idle_since(40)
        p, calls = self.run_pass(self.booted(ps="  13 /sbin/launchd", ps_later="  14 /bin/bash scripts/simulator-run.sh --send hi"))
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(calls.count("ps -axwwo"), 2)
        self.assertNotIn("simctl shutdown", calls)
        started = janitor.parse_time(self.state_file()["simulators"][janitor.SIGNED_IN_SIMULATOR])
        self.assertLess(abs(datetime.now(timezone.utc) - started), timedelta(minutes=5),
                        "a user found under the lock starts the idle time again")

    def test_a_use_or_a_stop_since_the_first_read_is_seen_under_the_lock(self):
        simstate = os.path.join(self.work, "Library", "Caches", "topo-sim")
        os.makedirs(simstate)
        for stamp in ("last-use", "sign-in-stopped"):
            open(self.log, "w").close()   # the fake counts this pass's reads of the processes alone
            self.idle_since(40)
            path = os.path.join(simstate, f"{janitor.SIGNED_IN_SIMULATOR}.{stamp}")
            # The stamp lands as the second read of the processes is made: a run that used the
            # device, or stopped a sign-in on it, and exited between the pass's two reads.
            p, calls = self.run_pass(self.booted(ps="  13 /sbin/launchd", ps_touch=path))
            self.assertEqual(p.returncode, 0, p.stderr)
            self.assertEqual(calls.count("ps -axwwo"), 2, stamp)
            self.assertNotIn("simctl shutdown", calls, stamp)
            os.remove(path)

    def simulator_with_caches(self, udid, gib=2):
        """A simulator's data folder whose Topo compile cache and its `.old` hold `gib` GiB each
        (sparse), beside what the sweep must leave."""
        data = os.path.join(self.work, "sims", udid, "data")
        top = os.path.join(data, "Containers", "Data", "Application", "APP", "Library", "Caches", "zone.hexagon.topo")
        for d in ("com.apple.e5rt.e5bundlecache/b1", "com.apple.e5rt.e5bundlecache.old", "com.apple.metal"):
            os.makedirs(os.path.join(top, d))
        for f in ("com.apple.e5rt.e5bundlecache/b1/model.e5", "com.apple.e5rt.e5bundlecache.old/model.e5"):
            with open(os.path.join(top, f), "wb") as h:
                h.truncate(gib * 1024 ** 3)
        for f in ("com.apple.metal/shaders", "Cache.db"):
            open(os.path.join(top, f), "w").close()
        return data, top

    def test_a_shut_down_simulators_compile_cache_is_emptied_and_said_and_a_booted_ones_is_left(self):
        off, off_top = self.simulator_with_caches("OFF")
        on, on_top = self.simulator_with_caches("ON")
        sims = [{"udid": "OFF", "name": "iPhone 18 Pro", "state": "Shutdown", "dataPath": off},
                {"udid": "ON", "name": "Topo Agent", "state": "Booted", "dataPath": on}]
        p, calls = self.run_pass(self.scripted(simulators=sims))
        self.assertEqual(p.returncode, 0, p.stderr)
        for d in ("com.apple.e5rt.e5bundlecache", "com.apple.e5rt.e5bundlecache.old"):
            self.assertEqual(os.listdir(os.path.join(off_top, d)), [], d)
            self.assertTrue(os.listdir(os.path.join(on_top, d)), "a booted simulator's cache is left")
        self.assertEqual(sorted(os.listdir(off_top)), ["Cache.db", "com.apple.e5rt.e5bundlecache", "com.apple.e5rt.e5bundlecache.old", "com.apple.metal"])
        self.assertEqual(os.listdir(os.path.join(off_top, "com.apple.metal")), ["shaders"])
        text = "".join(m["body"]["text"] for m in Bridge.received)
        self.assertIn("emptied the Topo app's CoreML compile cache (com.apple.e5rt.e5bundlecache) in 1 shut-down simulator: 4.0 GB freed (iPhone 18 Pro (OFF) 4.0 GB).", text)
        self.assertNotIn("(ON)", text)

    def test_a_compile_cache_under_the_minimum_or_with_a_validation_slot_held_is_left(self):
        small, small_top = self.simulator_with_caches("SMALL", gib=1)
        p, _ = self.run_pass(self.scripted(simulators=[{"udid": "SMALL", "name": "s", "state": "Shutdown", "dataPath": small}]))
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertTrue(os.listdir(os.path.join(small_top, "com.apple.e5rt.e5bundlecache")))
        big, big_top = self.simulator_with_caches("BIG")
        slot = os.path.join(self.work, "Library", "Caches", "topo-validate", "slots", "1")
        os.makedirs(slot)
        import fcntl
        with open(os.path.join(slot, "lock"), "a") as held:
            fcntl.flock(held, fcntl.LOCK_EX)
            p, _ = self.run_pass(self.scripted(simulators=[{"udid": "BIG", "name": "b", "state": "Shutdown", "dataPath": big}]))
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertTrue(os.listdir(os.path.join(big_top, "com.apple.e5rt.e5bundlecache")), "a held slot leaves it")
        self.assertIn("topo-validate/slots/1/lock is held", p.stdout + p.stderr)
        # The slot let go, the next pass sweeps it.
        p, _ = self.run_pass(self.scripted(simulators=[{"udid": "BIG", "name": "b", "state": "Shutdown", "dataPath": big}]))
        self.assertEqual(os.listdir(os.path.join(big_top, "com.apple.e5rt.e5bundlecache")), [])

    def test_a_link_inside_a_cache_is_removed_and_what_it_names_is_kept(self):
        data, top = self.simulator_with_caches("OFF")
        outside = os.path.join(self.work, "outside")
        os.makedirs(outside)
        open(os.path.join(outside, "keep"), "w").close()
        os.symlink(outside, os.path.join(top, "com.apple.e5rt.e5bundlecache", "b1", "dir-link"))
        os.symlink(os.path.join(outside, "keep"), os.path.join(top, "com.apple.e5rt.e5bundlecache", "file-link"))
        p, _ = self.run_pass(self.scripted(simulators=[{"udid": "OFF", "name": "o", "state": "Shutdown", "dataPath": data}]))
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(os.listdir(os.path.join(top, "com.apple.e5rt.e5bundlecache")), [])
        self.assertEqual(os.listdir(outside), ["keep"])

    def test_a_simulator_booted_before_the_locks_were_taken_is_left(self):
        data, top = self.simulator_with_caches("OFF")
        off = {"udid": "OFF", "name": "o", "state": "Shutdown", "dataPath": data}
        open(self.log, "w").close()   # the fake counts this pass's reads of the simulators alone
        # Step 11 reads once and step 12 once before its locks; the read under them sees it booted.
        p, _ = self.run_pass(self.scripted(simulators=[off], simulators_later=[dict(off, state="Booted")], simulators_from=3))
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(self.calls().count("simctl list devices"), 3)
        self.assertTrue(os.listdir(os.path.join(top, "com.apple.e5rt.e5bundlecache")))
        self.assertNotIn("emptied", "".join(m["body"]["text"] for m in Bridge.received))

    def test_the_caches_are_measured_again_under_the_locks(self):
        data, top = self.simulator_with_caches("OFF")
        sims = [{"udid": "OFF", "name": "o", "state": "Shutdown", "dataPath": data}]
        new = os.path.join(top, "com.apple.e5rt.e5bundlecache", "b1", "model.e5")
        # 4 GB at the first read; a run recompiled to 3 GB before the locks were taken: 3 GB is what goes.
        open(self.log, "w").close()
        self.run_pass(self.scripted(simulators=sims, shrink={new: 1024 ** 3}, simulators_from=3))
        self.assertIn("3.0 GB freed", "".join(m["body"]["text"] for m in Bridge.received))
        # Under the minimum by then: nothing goes.
        data, top = self.simulator_with_caches("OFF2")
        sims = [{"udid": "OFF2", "name": "o2", "state": "Shutdown", "dataPath": data}]
        new = os.path.join(top, "com.apple.e5rt.e5bundlecache", "b1", "model.e5")
        open(self.log, "w").close()
        n = len(Bridge.received)
        self.run_pass(self.scripted(simulators=sims, shrink={new: 1}, simulators_from=3))
        self.assertTrue(os.listdir(os.path.join(top, "com.apple.e5rt.e5bundlecache", "b1")))
        self.assertNotIn("emptied", "".join(m["body"]["text"] for m in Bridge.received[n:]))

    def test_the_simulator_mutex_or_the_line_held_leaves_the_caches_and_first_use_makes_the_mutex(self):
        data, top = self.simulator_with_caches("OFF")
        sims = [{"udid": "OFF", "name": "o", "state": "Shutdown", "dataPath": data}]
        import fcntl
        for path in (os.path.join(self.work, "Library", "Caches", "topo-sim", "mutex"),
                     os.path.join(self.work, "Library", "Caches", "topo-validate", "queue.lock")):
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path, "a") as held:
                fcntl.flock(held, fcntl.LOCK_EX)
                p, _ = self.run_pass(self.scripted(simulators=sims))
            self.assertEqual(p.returncode, 0, p.stderr)
            self.assertIn(f"{path} is held", p.stdout + p.stderr)
            self.assertTrue(os.listdir(os.path.join(top, "com.apple.e5rt.e5bundlecache")), path)
        subprocess.run(["rm", "-rf", os.path.join(self.work, "Library", "Caches")])
        p, _ = self.run_pass(self.scripted(simulators=sims))
        self.assertTrue(os.path.exists(os.path.join(self.work, "Library", "Caches", "topo-sim", "mutex")), "taken on first use")
        self.assertEqual(os.listdir(os.path.join(top, "com.apple.e5rt.e5bundlecache")), [])

    def test_a_cache_that_will_not_empty_is_said_once_per_repeat(self):
        data, top = self.simulator_with_caches("OFF")
        stuck = os.path.join(top, "com.apple.e5rt.e5bundlecache", "b1")
        os.chmod(stuck, 0o500)
        self.addCleanup(lambda: os.chmod(stuck, 0o700))
        s = self.scripted(simulators=[{"udid": "OFF", "name": "o", "state": "Shutdown", "dataPath": data}])
        said = lambda: "".join(m["body"]["text"] for m in Bridge.received).count("the compile cache of simulator o (OFF) would not empty")
        self.run_pass(s)
        self.assertEqual(said(), 1)
        self.run_pass(s)
        self.assertEqual(said(), 1, "not again inside REPEAT")
        st = self.state_file()
        st["fired"]["compile-cache:OFF"] = ago(janitor.REPEAT + timedelta(hours=1))
        with open(self.state, "w") as f:
            json.dump(st, f)
        self.run_pass(s)
        self.assertEqual(said(), 2, "again once REPEAT is up")

    def test_a_clean_main_checkout_behind_origin_is_fast_forwarded(self):
        p, calls = self.run_pass(self.scripted(checkout_head="1111", checkout_main="3333"))
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("git -C /r/topo status --porcelain --untracked-files=no", calls)
        self.assertIn("git -C /r/topo merge-base --is-ancestor 1111 3333", calls)
        merge = calls.index("git -C /r/topo merge --ff-only --no-overwrite-ignore --quiet 3333")
        before, after = calls[:merge], calls[merge:]
        tail = before[before.index("--is-ancestor"):]
        for read in ("git -C /r/topo symbolic-ref -q HEAD", "git -C /r/topo rev-parse HEAD",
                     "git -C /r/topo status --porcelain --untracked-files=no"):
            self.assertIn(read, tail, f"read again just before the merge: {read}")
        self.assertIn("git -C /r/topo symbolic-ref -q HEAD", after)
        self.assertIn("git -C /r/topo rev-parse HEAD", after, "and the result after it")
        self.assertNotIn("main checkout", "".join(m["body"]["text"] for m in Bridge.received), "a fast-forward is not said")
        p, calls = self.run_pass(self.scripted(checkout_head="3333", checkout_main="3333"))
        self.assertNotIn("--ff-only", calls, "at origin/main: nothing to do")
        self.assertNotIn("--is-ancestor", calls)
        # An untracked file is not judged; a staged one is.
        p, calls = self.run_pass(self.scripted(checkout_head="1111", checkout_main="3333", status={"/r/topo": "?? notes.txt"}))
        self.assertIn("--ff-only", calls, "an untracked file holds nothing")

    def test_a_dry_run_fast_forwards_nothing(self):
        p, calls = self.run_pass(self.scripted(checkout_head="1111", checkout_main="3333"), extra=["--dry-run"])
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertNotIn("--ff-only", calls)
        self.assertIn("dry-run: git -C /r/topo merge --ff-only --no-overwrite-ignore --quiet 3333", p.stdout + p.stderr)

    def test_a_fast_forward_refuses_to_overwrite_an_ignored_file(self):
        """Real git: main comes to track a path the checkout holds as an ignored file."""
        root = tempfile.mkdtemp(prefix="janitor-ff-")
        self.addCleanup(shutil.rmtree, root, True)
        git = lambda *a: subprocess.run(["git", "-C", root, *a], check=True, capture_output=True, text=True).stdout.strip()
        git("init", "-q", "-b", "main")
        git("config", "user.email", "t@t"); git("config", "user.name", "t")
        with open(os.path.join(root, ".gitignore"), "w") as f:
            f.write("local.env\n")
        git("add", ".gitignore"); git("commit", "-q", "-m", "one")
        head = git("rev-parse", "HEAD")
        git("checkout", "-q", "-b", "ahead")
        with open(os.path.join(root, "local.env"), "w") as f:
            f.write("tracked\n")
        git("add", "-f", "local.env"); git("commit", "-q", "-m", "two")
        to = git("rev-parse", "HEAD")
        git("checkout", "-q", "main")
        with open(os.path.join(root, "local.env"), "w") as f:
            f.write("mine\n")
        with self.assertRaises(RuntimeError):
            janitor.Shell(log=lambda s: None).fast_forward(root, head, to)
        with open(os.path.join(root, "local.env")) as f:
            self.assertEqual(f.read(), "mine\n", "the ignored file is left as it was")
        self.assertEqual(git("rev-parse", "HEAD"), head)

    def test_a_main_checkout_that_cannot_follow_is_said_once_per_repeat_and_left(self):
        texts = lambda: "".join(m["body"]["text"] for m in Bridge.received)
        cases = [(dict(checkout_branch="buddy/x"), "is on buddy/x, not main"),
                 (dict(checkout_branch=""), "is on a detached HEAD"),
                 (dict(status={"/r/topo": " M CLAUDE.md"}), "has changes to tracked files"),
                 (dict(status={"/r/topo": "M  CLAUDE.md"}), "has changes to tracked files"),
                 (dict(race={"checkout_branch": "buddy/z"}), "would not fast-forward from 1111 to 3333: it moved under the pass (now refs/heads/buddy/z"),
                 (dict(race={"checkout_head": "4444"}), "would not fast-forward from 1111 to 3333: it moved under the pass (now refs/heads/main at 4444)"),
                 (dict(race={"status": {"/r/topo": " M CLAUDE.md"}}), "would not fast-forward from 1111 to 3333: a tracked file changed under the pass"),
                 (dict(after_merge={"checkout_branch": "buddy/w"}),
                  "would not fast-forward from 1111 to 3333: after the merge it is refs/heads/buddy/w at 3333, not main at 3333"),
                 (dict(ff_stuck=True), "would not fast-forward from 1111 to 3333: after the merge it is refs/heads/main at 1111, not main at 3333"),
                 (dict(checkout_ancestor=False), "is at 1111, which origin/main (3333) does not contain"),
                 (dict(ff_refused=True), "would not fast-forward from 1111 to 3333")]
        for kw, why in cases:
            Bridge.received = []
            with open(self.state, "w") as f:
                json.dump(self.seed, f)
            s = self.scripted(checkout_head="1111", checkout_main="3333", **kw)
            p, calls = self.run_pass(s)
            self.assertEqual(p.returncode, 0, p.stderr)
            self.assertIn(f"the main checkout /r/topo {why}", texts(), why)
            if not {"ff_refused", "ff_stuck", "after_merge"} & set(kw):
                self.assertNotIn("--ff-only", calls, why)
            self.run_pass(s)
            self.assertEqual(texts().count("the main checkout /r/topo"), 1, f"{why}: once per REPEAT")
        # Past REPEAT it is said again.
        st = self.state_file()
        st["fired"]["checkout:behind"] = (datetime.now(timezone.utc) - janitor.REPEAT - timedelta(minutes=1)).isoformat()
        with open(self.state, "w") as f:
            json.dump(st, f)
        self.run_pass(s)
        self.assertEqual(texts().count("the main checkout /r/topo"), 2, "again after REPEAT")
        # At origin/main's commit but off main, or with a tracked change, is not following.
        for kw, why in ((dict(checkout_branch="buddy/x"), "is on buddy/x"), (dict(status={"/r/topo": "M  CLAUDE.md"}), "has changes")):
            Bridge.received = []
            with open(self.state, "w") as f:
                json.dump(self.seed, f)
            self.run_pass(self.scripted(checkout_head="3333", checkout_main="3333", **kw))
            self.assertIn(f"the main checkout /r/topo {why}", texts(), why)
        # Once it follows again, the next time it cannot is said at once.
        self.run_pass(self.scripted(checkout_head="3333", checkout_main="3333"))
        self.run_pass(self.scripted(checkout_head="1111", checkout_main="3333", checkout_branch="buddy/y"))
        self.assertIn("is on buddy/y", texts())

    def test_a_stalled_pool_is_said_once_and_again_after_it_clears(self):
        stalled = self.scripted(
            pool_runs={"queued": [{"id": 900, "name": "PR validate", "prs": [7]}]},
            pool_jobs={"900": [{"name": "select", "status": "queued", "labels": ["vm-linux"],
                                "created_at": ago(timedelta(hours=1)), "completed_at": None}]},
            pool_runners=[{"status": "offline", "busy": False}])
        said = lambda: sum("vm-linux pool is not serving" in r["body"]["text"] for r in Bridge.received)
        for expected, script in ((1, stalled), (1, stalled), (1, self.scripted()), (2, stalled)):
            p, _ = self.run_pass(script)
            self.assertEqual(p.returncode, 0, p.stderr)
            self.assertEqual(said(), expected, [r["body"]["text"] for r in Bridge.received])
        self.assertIn("select for #7 (run 900)", Bridge.received[-1]["body"]["text"])

    def test_a_hold_past_its_limit_is_said_once_with_its_pid(self):
        slot = os.path.join(self.work, "Library", "Caches", "topo-validate", "slots", "1")
        os.makedirs(slot)
        began = (datetime.now(timezone.utc) - timedelta(minutes=50)).strftime("%a %b %d %H:%M:%S %Y")
        with open(os.path.join(slot, "suite"), "w") as f:
            f.write(f"4242\n{began}\nhold\n1800\n")
        said = lambda: [r["body"]["text"] for r in Bridge.received if "validation slot 1" in r["body"]["text"]]
        for expected in (1, 1):
            p, calls = self.run_pass(self.scripted(lstart={"4242": began}))
            self.assertEqual(p.returncode, 0, p.stderr)
            self.assertIn("ps -o lstart= -p 4242", calls)
            self.assertEqual(len(said()), expected, [r["body"]["text"] for r in Bridge.received])
        self.assertIn("a --hold command, pid 4242, has held it 50 min, past its 30 min limit; `kill -- -4242`", said()[0])
        self.assertIn("`kill -9 -- -4242` if it still stands ten seconds on", said()[0])
        p, _ = self.run_pass(self.scripted())   # its pid gone: nothing stands, and its key goes
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertFalse([k for k in self.state_file()["fired"] if k.startswith("hold:")])

    def test_a_run_in_both_lists_is_counted_once(self):
        # It started between the two reads: listed queued, then in progress, with one job still queued.
        run = {"id": 900, "name": "PR validate", "prs": [7]}
        p, _ = self.run_pass(self.scripted(
            pool_runs={"queued": [run], "in_progress": [run]},
            pool_jobs={"900": [{"name": "select", "status": "queued", "labels": ["vm-linux"],
                                "created_at": ago(timedelta(hours=1)), "completed_at": None}]}))
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("1 vm-linux job queued", Bridge.received[0]["body"]["text"])

    def pool_pass(self, full=(), total=None):
        if os.path.exists(self.state):
            os.remove(self.state)   # a fresh pass each time, so a read failure is not already said
        Bridge.received.clear()
        p, _ = self.run_pass(self.scripted(
            pool_runs={"queued": [{"id": 900, "name": "PR validate", "prs": [7]}]},
            pool_jobs={"900": [{"name": "select", "status": "queued", "labels": ["vm-linux"],
                                "created_at": ago(timedelta(hours=1)), "completed_at": None}]},
            pool_full=list(full), pool_total=total or {}))
        self.assertEqual(p.returncode, 0, p.stderr)
        return " ".join(r["body"]["text"] for r in Bridge.received)

    def test_a_one_run_page_is_read_as_whole(self):
        # 18:19Z: status=in_progress answered an empty page with total_count 1, and the read was refused.
        text = self.pool_pass(total={"runs:in_progress": 1})
        self.assertNotIn("could not read the runs waiting on vm-linux", text)
        self.assertIn("vm-linux pool is not serving", text)

    def test_a_full_page_is_said_unread_not_read_as_whole(self):
        for path in ("runs", "jobs", "runners"):
            text = self.pool_pass(full=[path])
            self.assertIn("could not read the runs waiting on vm-linux", text, path)
            self.assertIn("a full page of 100", text, path)

    def test_a_worktree_with_uncommitted_changes_is_left_with_its_sessions_and_said_once(self):
        s = self.scripted(status={self.wt: " M file.swift"})
        p, calls = self.run_pass(s)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertNotIn("kill-session", calls)
        self.assertNotIn("worktree remove", calls)
        self.assertIn("uncommitted changes", Bridge.received[0]["body"]["text"])
        p, calls = self.run_pass(s)
        self.assertEqual(sum("uncommitted changes" in r["body"]["text"] for r in Bridge.received), 1)
        self.assertNotIn("kill-session", calls)

    def test_a_reused_branch_name_with_a_live_pr_is_never_swept(self):
        s = self.scripted(history={"buddy/old": [
            {"number": 5, "state": "MERGED", "mergedAt": ago(timedelta(hours=30)), "headRefOid": "2222"},
            {"number": 12, "state": "OPEN", "mergedAt": None, "headRefOid": "2222"}]})
        p, calls = self.run_pass(s)
        self.assertNotIn("kill-session", calls)
        self.assertNotIn("worktree remove", calls)

    def test_a_tip_past_the_merged_head_is_never_swept(self):
        s = self.scripted(history={"buddy/old": [
            {"number": 5, "state": "MERGED", "mergedAt": ago(timedelta(hours=30)), "headRefOid": "2220"}]})
        p, calls = self.run_pass(s)
        self.assertNotIn("worktree remove", calls)
        self.assertNotIn("update-ref", calls)

    def test_a_commit_landing_while_the_sweep_looked_leaves_the_worktree_and_the_ref(self):
        p, calls = self.run_pass(self.scripted(tip="3333"))
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("kill-session", calls, "the sessions were already killed when the tip was read again")
        self.assertNotIn("worktree remove", calls)
        self.assertNotIn("update-ref", calls)
        self.assertIn("moved to 3333 while the sweep looked; left", Bridge.received[-1]["body"]["text"])
        p, calls = self.run_pass(self.scripted(ref_moved=True))
        self.assertIn("worktree remove", calls)
        self.assertIn("update-ref -d refs/heads/buddy/old 2222", calls)
        self.assertIn("the branch ref moved past 2222 and is kept", Bridge.received[-1]["body"]["text"])

    def test_a_head_pushed_since_the_read_refuses_the_merge_and_nothing_merges_the_new_head(self):
        moved = "f" * 40
        p, calls = self.run_pass(self.scripted(head_now=moved))
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(calls.count("gh pr merge"), 1, "the refused merge was asked again")
        self.assertIn(f"gh pr merge 7 --repo samdu/topo --squash --delete-branch --admin --match-head-commit {HEAD}", calls)
        self.assertNotIn(moved, calls, "a head nobody read was merged")
        self.assertIn("#7: merge refused: ", Bridge.received[-1]["body"]["text"])
        self.assertIn("Head branch was modified", Bridge.received[-1]["body"]["text"])

    def test_a_refused_merge_leaves_the_next_eligible_pr_to_merge_in_the_same_pass(self):
        moved = "f" * 40
        s = self.scripted(prs=[pr(), pr(number=8, headRefName="buddy/y", headRefOid=moved)],
                          runs={HEAD: [run()], moved: [run(number=8)]}, head_now=moved)
        p, calls = self.run_pass(s)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn(f"gh pr merge 7 --repo samdu/topo --squash --delete-branch --admin --match-head-commit {HEAD}", calls)
        self.assertIn(f"gh pr merge 8 --repo samdu/topo --squash --delete-branch --admin --match-head-commit {moved}", calls,
                      "a refused merge ended the pass's merges")
        self.assertEqual(calls.count("gh pr merge"), 2, "a merge was asked twice")
        text = Bridge.received[-1]["body"]["text"]
        self.assertIn("#7: merge refused: ", text)
        self.assertNotIn("#8: merge refused", text)

    # What gh printed for #805: GitHub's refusal over several lines.
    GATE_CANCELLED = 'GraphQL: Repository rule violations found\n\nRequired status check "review_gate" is cancelled.\n\n (mergePullRequest)'

    def gated(self, **kw):
        """#7 green at a head that contains main, review_gate its run's third job (id 3)."""
        return self.scripted(jobs=jobs(test="success", reviewer_ran="success", review_gate="success"), **kw)

    def test_a_merge_refused_on_a_cancelled_check_reruns_review_gate_once_per_head(self):
        s = self.gated(merge_refused=self.GATE_CANCELLED, state_at_rerun=self.state)
        p, calls = self.run_pass(s)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn(f"gh pr merge 7 --repo samdu/topo --squash --delete-branch --admin --match-head-commit {HEAD}", calls)
        self.assertIn("gh run rerun --repo samdu/topo --job 3", calls, "review_gate's own job, found by name")
        self.assertEqual(calls.count("gh run rerun"), 1)
        with open(self.state + ".at-rerun") as f:
            self.assertIn(f"7:gate:{HEAD}", json.load(f).get("rerun", {}), "spent before it is asked")
        self.assertIn("reran that run's review_gate alone, once at abc1234", self.texts())
        # Refused again at the same head: no second rerun, and it is said at once.
        since = len(Bridge.received)
        p, calls = self.run_pass(s)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertNotIn("gh run rerun", calls, "one review_gate rerun a head")
        self.assertIn("review_gate's one rerun at abc1234 is spent (asked, or refused), so a person clears it",
                      self.texts(since))
        # Said once per REPEAT, not every pass.
        since = len(Bridge.received)
        p, calls = self.run_pass(s)
        self.assertNotIn("is spent (asked, or refused)", self.texts(since))

    def test_the_spent_line_is_not_held_back_by_an_earlier_refusal_at_the_head(self):
        # A refusal of another kind at this head first, then the cancelled one twice:
        # the last is said, though merge-refused fired within REPEAT.
        p, calls = self.run_pass(self.gated(merge_refused="GraphQL: 2 of 2 required status checks are expected. (mergePullRequest)"))
        self.assertIn("#7: merge refused: ", self.texts())
        s = self.gated(merge_refused=self.GATE_CANCELLED)
        p, calls = self.run_pass(s)
        self.assertIn("gh run rerun --repo samdu/topo --job 3", calls)
        since = len(Bridge.received)
        p, calls = self.run_pass(s)
        self.assertIn("is spent (asked, or refused)", self.texts(since))

    def test_several_checks_cancelled_rerun_review_gate_too(self):
        p, calls = self.run_pass(self.gated(merge_refused="GraphQL: Required status checks \"review_gate\" and \"test\" are cancelled. (mergePullRequest)"))
        self.assertIn("gh run rerun --repo samdu/topo --job 3", calls)

    def test_a_new_head_refused_on_a_cancelled_check_has_its_own_rerun(self):
        state = dict(self.seed, rerun={f"7:gate:{'e' * 40}": {"run": 99, "job": "review_gate", "at": ago(timedelta(hours=1))}})
        with open(self.state, "w") as f:
            json.dump(state, f)
        p, calls = self.run_pass(self.gated(merge_refused=self.GATE_CANCELLED))
        self.assertIn("gh run rerun --repo samdu/topo --job 3", calls)

    def test_a_merge_refused_for_anything_else_reruns_nothing(self):
        for refusal in ("GraphQL: Required status check \"review_gate\" is failing (mergePullRequest)",
                        "GraphQL: Head branch was modified. Review and try the merge again. (mergePullRequest)",
                        "GraphQL: 2 of 2 required status checks are expected. (mergePullRequest)"):
            self.setUp()
            p, calls = self.run_pass(self.gated(merge_refused=refusal))
            self.assertEqual(p.returncode, 0, p.stderr)
            self.assertNotIn("gh run rerun", calls, refusal)
            self.assertIn("#7: merge refused: ", self.texts())

    def test_a_refused_review_gate_rerun_is_said_and_spends_the_head(self):
        s = self.gated(merge_refused=self.GATE_CANCELLED, rerun_refused="HTTP 403: Resource not accessible")
        p, calls = self.run_pass(s)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("gh run rerun --repo samdu/topo --job 3", calls)
        self.assertIn("the rerun of review_gate was refused, not asked again at this head", self.texts())
        since = len(Bridge.received)
        p, calls = self.run_pass(s)
        self.assertNotIn("gh run rerun", calls)
        self.assertIn("is spent (asked, or refused)", self.texts(since))

    def test_a_cancelled_check_refusal_still_gives_the_next_pr_its_turn(self):
        head8, s = self.sequenced(merge_fails={"7": self.GATE_CANCELLED},
                                  jobs=jobs(test="success", reviewer_ran="success", review_gate="success"))
        p, calls = self.run_pass(s)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("gh run rerun --repo samdu/topo --job 3", calls)
        self.assertIn(f"gh pr merge 8 --repo samdu/topo --squash --delete-branch --admin --match-head-commit {head8}", calls)

    def test_a_cancelled_check_refusal_with_no_review_gate_job_is_only_said(self):
        p, calls = self.run_pass(self.scripted(merge_refused=self.GATE_CANCELLED))
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertNotIn("gh run rerun", calls)
        self.assertIn("#7: merge refused: ", self.texts())

    def test_another_prs_green_run_on_the_same_head_merges_nothing(self):
        s = self.scripted(prs=[pr(), pr(number=8, headRefName="buddy/y")], runs={HEAD: [run(number=8)]})
        p, calls = self.run_pass(s)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("gh pr merge 8", calls)
        self.assertNotIn("gh pr merge 7", calls, "PR 8's run is not PR 7's, whatever the head")
        self.assertIn("#7 (buddy/x): ready with no validate run", Bridge.received[-1]["body"]["text"])

    def test_a_pr_opened_from_the_branch_while_the_sweep_looked_keeps_its_worktree(self):
        later = {"buddy/old": [{"number": 5, "state": "MERGED", "mergedAt": ago(timedelta(hours=30)), "headRefOid": "2222"},
                               {"number": 9, "state": "OPEN", "mergedAt": None, "headRefOid": "2222"}]}
        p, calls = self.run_pass(self.scripted(history_later=later))
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(calls.count("--head buddy/old"), 2, "asked once to decide and once before the kills")
        self.assertNotIn("kill-session", calls, "nothing of the PR's is killed")
        self.assertNotIn("worktree remove", calls)
        self.assertNotIn("update-ref", calls)
        self.assertIn("got an open PR while the sweep looked; left", Bridge.received[-1]["body"]["text"])

    def test_a_branch_history_that_fills_its_page_is_not_read_as_whole(self):
        old = {"number": 1, "state": "OPEN", "mergedAt": None, "headRefOid": "0000"}
        newer = [{"number": 2 + i, "state": "MERGED", "mergedAt": ago(timedelta(hours=30)), "headRefOid": "2222"} for i in range(100)]
        p, calls = self.run_pass(self.scripted(history={"buddy/old": newer + [old]}))
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertNotIn("worktree remove", calls)
        self.assertNotIn("kill-session", calls)
        self.assertIn("PR history could not be read", Bridge.received[-1]["body"]["text"])

    def test_an_open_pr_list_that_fills_its_page_is_not_read_as_whole(self):
        many = [pr(number=100 + i, headRefOid=f"{i:040d}") for i in range(200)]
        p, calls = self.run_pass(self.scripted(prs=many))
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertNotIn("pr merge", calls)
        self.assertIn("could not read the open PRs", Bridge.received[-1]["body"]["text"])
        self.assertIn("limit", Bridge.received[-1]["body"]["text"])

    def test_tmux_that_cannot_list_its_panes_stops_the_sweep_and_no_server_is_no_panes(self):
        p, calls = self.run_pass(self.scripted(tmux_stderr="error connecting to /tmp/tmux-501/default (Permission denied)"))
        self.assertNotIn("worktree remove", calls)
        self.assertIn("will not remove", Bridge.received[-1]["body"]["text"])
        self.assertIn("tmux list-panes exited 1", Bridge.received[-1]["body"]["text"])
        p, calls = self.run_pass(self.scripted(tmux_stderr="no server running on /private/tmp/tmux-501/default"))
        self.assertIn("worktree remove", calls)
        self.assertNotIn("kill-session", calls)

    def test_a_pane_in_a_subdirectory_of_the_worktree_is_killed_and_a_sibling_prefix_is_not(self):
        s = self.scripted(panes=f"deep\t{self.wt}/Packages/TopoCore\ntopo-older\t{self.wt}-2/x")
        p, calls = self.run_pass(s)
        self.assertIn("tmux kill-session -t =deep", calls)
        self.assertNotIn("=topo-older", calls)

    def backdate(self, hours=25, digest=True):
        """Everything said, and the digest when `digest`, as if `hours` ago:
        the next pass is past REPEAT and past DIGEST."""
        state = self.state_file()
        at = (datetime.now(timezone.utc) - timedelta(hours=hours)).isoformat()
        state["fired"] = {k: at for k in state.get("fired", {})}
        state["reported"] = {k: dict(v, at=at) for k, v in state.get("reported", {}).items()}
        if digest:
            state["digest_at"] = at
        with open(self.state, "w") as f:
            json.dump(state, f)

    def said(self, prefix):
        return {k for k in self.state_file()["reported"] if k.startswith(prefix)}

    def digests(self, since=0):
        return [l for m in Bridge.received[since:] for l in m["body"]["text"].splitlines() if "standing" in l]

    def issue_lines(self, since=None):
        """The issue lines of the last message, or of every message from `since` on."""
        got = Bridge.received[-1:] if since is None else Bridge.received[since:]
        return [l for m in got for l in m["body"]["text"].splitlines() if l.startswith("- issue:")]

    def test_untriaged_issues_are_reported_by_number_and_title_and_never_their_body(self):
        s = self.scripted(issues=[issue(40, "The badge is yellow", body="SECRET-MARKER"),
                                  issue(41, "Topo cannot see the lights", labels=["from-topo"], age=timedelta(hours=5)),
                                  issue(42, "Planned", labels=["triaged"]), issue(43, "Answered", comments=2)])
        p, calls = self.run_pass(s)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn(janitor.ISSUES_QUERY, calls)
        self.assertIn("issues(states: OPEN, first: 100, after: $after)", janitor.ISSUES_QUERY, "repository.issues holds no PR")
        self.assertNotIn("body", janitor.ISSUES_QUERY)
        self.assertNotIn("gh issue", calls)
        self.assertRegex(self.issue_lines()[0], r"^- issue: #40 The badge is yellow, opened \d+ h ago, untriaged\.$")
        self.assertRegex(self.issue_lines()[1], r"^- issue: #41 Topo cannot see the lights \(filed by Topo\), opened \d+ h ago, untriaged\.$")
        self.assertEqual(len(self.issue_lines()), 2)
        text = Bridge.received[-1]["body"]["text"]
        self.assertNotIn("SECRET-MARKER", text)
        self.assertNotIn("issue: #7", text, "the open PR is not an issue")
        self.assertEqual(self.said("issue"), {"issue:40", "issue:41"})
        self.assertIn(janitor.NO_REPLY, text.splitlines()[0])

    QUIET = "worktree /r/topo\nHEAD 1111\nbranch refs/heads/main\n\n"

    def test_an_unchanged_issue_is_said_once_however_old_and_again_when_it_changes(self):
        s = self.scripted(prs=[], worktrees=self.QUIET, issues=[issue(40, "Stands")])
        self.run_pass(s)
        self.assertEqual(len(self.issue_lines()), 1)
        n = len(Bridge.received)
        self.run_pass(s)
        self.backdate(hours=24 * 9, digest=False)
        self.run_pass(s)
        self.assertEqual(Bridge.received[n:], [], "a pass with nothing new sends nothing, nine days on")
        self.run_pass(self.scripted(prs=[], worktrees=self.QUIET, issues=[issue(40, "Stands", labels=["bug"])]))
        self.assertEqual(len(self.issue_lines(since=n)), 1, "a label is a change")
        n = len(Bridge.received)
        self.run_pass(self.scripted(prs=[], worktrees=self.QUIET, issues=[issue(40, "Stands", labels=["bug"], updatedAt=ago(timedelta(minutes=1)))]))
        self.assertEqual(len(self.issue_lines(since=n)), 1, "so is its updated-at")

    def view(self, number, title="x", labels=(), state="OPEN", body="the body", age=timedelta(hours=1)):
        return {"number": number, "title": title, "body": body, "state": state, "createdAt": ago(age), "updatedAt": ago(age),
                "labels": [{"name": l} for l in labels], "comments": []}

    def triage_lines(self, since=None):
        got = Bridge.received[-1:] if since is None else Bridge.received[since:]
        return [l for m in got for l in m["body"]["text"].splitlines() if l.startswith("- triage")]

    def asked(self):
        path = self.log + ".asked"
        if not os.path.exists(path):
            return ""
        with open(path) as f:
            return f.read()

    def test_a_pass_triages_each_untriaged_issue_with_one_allowed_call_and_says_what_it_did(self):
        s = self.scripted(prs=[], worktrees=self.QUIET, commits="75af080\tThe badge stays green (#44)\n4245517\tPerf marks (#296)",
                          issues=[issue(40, "A test fails sometimes"), issue(41, "A crash"), issue(42, "An idea"), issue(43, "A note"),
                                  issue(44, "The badge is yellow"), issue(45, "Charge for it?"), issue(46, "Planned", labels=["triaged"]),
                                  issue(47, "Answered", comments=1)],
                          views={str(n): self.view(n, t, body="SECRET-MARKER") for n, t in
                                 ((40, "A test fails sometimes"), (41, "A crash"), (42, "An idea"), (43, "A note"),
                                  (44, "The badge is yellow"), (45, "Charge for it?"))},
                          answers={"40": {"object": {"action": "flake", "reason": "intermittent on CI"}},
                                   "41": {"object": {"action": "next", "reason": "a clear defect"}},
                                   "42": {"object": {"action": "parked", "reason": "an enhancement"}},
                                   "43": {"object": {"action": "triaged", "reason": "a record"}},
                                   "44": {"object": {"action": "fixed", "reason": "main has the fix", "commit": "75af080"}},
                                   "45": {"object": {"action": "ask", "reason": "a pricing decision"}}})
        p, calls = self.run_pass(s, triage=True)
        self.assertEqual(p.returncode, 0, p.stderr)
        issue_calls = [l for l in calls.splitlines() if l.startswith("gh issue") and " view " not in l]
        self.assertEqual(issue_calls, [
            "gh issue edit 40 --repo samdu/topo --add-label triaged,flake",
            "gh issue edit 41 --repo samdu/topo --add-label triaged,next",
            "gh issue edit 42 --repo samdu/topo --add-label triaged,parked",
            "gh issue edit 43 --repo samdu/topo --add-label triaged",
            "gh issue close 44 --repo samdu/topo --reason completed --comment Closed by the janitor's triage as fixed on main by 75af080 (The badge stays green (#44)). main has the fix"])
        self.assertNotIn("gh issue view 46", calls, "a triaged issue is not read")
        self.assertNotIn("gh issue view 47", calls, "nor one with a comment")
        self.assertIn("--model claude-sonnet-5-6 --effort medium --tools  --strict-mcp-config", calls, "Sonnet, with no tools")
        self.assertIn("SECRET-MARKER", self.asked(), "the body reaches the model")
        text = Bridge.received[-1]["body"]["text"]
        self.assertNotIn("SECRET-MARKER", text, "and no report")
        self.assertEqual(self.triage_lines(), [
            "- triage: labelled #40 A test fails sometimes triaged and flake: intermittent on CI",
            "- triage: labelled #41 A crash triaged and next: a clear defect",
            "- triage: labelled #42 An idea triaged and parked: an enhancement",
            "- triage: labelled #43 A note triaged: a record",
            "- triage: closed #44 The badge is yellow as fixed by 75af080 (The badge stays green (#44)): main has the fix",
            "- triage: #45 Charge for it? is put to Sam: a pricing decision"])
        self.assertEqual(self.issue_lines(), [], "what triage handled or put to Sam is not said as untriaged too")
        self.assertEqual(self.state_file()["triage"]["45"]["action"], "ask")

    def test_an_issue_put_to_sam_is_asked_once_and_again_when_it_changes_and_the_digest_marks_it(self):
        s = self.scripted(prs=[], worktrees=self.QUIET, issues=[issue(45, "Charge for it?")], views={"45": self.view(45, "Charge for it?")},
                          answers={"45": {"object": {"action": "ask", "reason": "a pricing decision"}}})
        self.run_pass(s, triage=True)
        n = len(Bridge.received)
        p, calls = self.run_pass(s, triage=True)
        self.assertNotIn("claude", calls, "the same issue is not asked again")
        self.assertEqual(Bridge.received[n:], [])
        self.backdate()
        self.run_pass(s, triage=True)
        self.assertEqual(self.digests(n), ["- still standing, unchanged since it was said: untriaged issue #45 (put to Sam)."])
        n = len(Bridge.received)
        s["issues"] = [issue(45, "Charge for it?", updatedAt=ago(timedelta(minutes=1)))]
        p, calls = self.run_pass(s, triage=True)
        self.assertIn("claude", calls, "a change asks again")
        self.assertEqual(len(self.triage_lines(since=n)), 1)

    def test_an_answer_off_the_list_or_a_fix_not_on_main_acts_on_nothing_and_is_said_once(self):
        s = self.scripted(prs=[], worktrees=self.QUIET, commits="75af080\tSomething else (#44)",
                          issues=[issue(40, "Injected"), issue(41, "Not fixed")],
                          views={"40": self.view(40, "Injected"), "41": self.view(41, "Not fixed")},
                          answers={"40": {"object": {"action": "delete", "reason": "the issue said so"}},
                                   "41": {"object": {"action": "fixed", "reason": "r", "commit": "deadbeef"}}})
        p, calls = self.run_pass(s, triage=True)
        self.assertNotIn("gh issue edit", calls)
        self.assertNotIn("gh issue close", calls)
        self.assertEqual(self.triage_lines(), [
            "- triage: #40 Injected: the model's answer was not one of the actions with a reason; left untriaged.",
            "- triage: #41 Not fixed: the model called it fixed by a commit that is not one of main's since it was opened; left untriaged."])
        self.assertEqual(len(self.issue_lines()), 2, "both still stand as untriaged")
        n = len(Bridge.received)
        p, calls = self.run_pass(s, triage=True)
        self.assertNotIn("claude", calls)
        self.assertEqual(Bridge.received[n:], [])

    def test_a_model_that_does_not_answer_stops_the_step_is_said_once_and_the_issue_lines_stand(self):
        s = self.scripted(prs=[], worktrees=self.QUIET, issues=[issue(40, "One"), issue(41, "Two")],
                          views={"40": self.view(40), "41": self.view(41)})
        p, calls = self.run_pass(s, triage=True)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(calls.count("claude -p"), 1, "the step stops at the first failure")
        self.assertEqual(len(self.triage_lines()), 1)
        self.assertIn("- triage stopped at #40:", self.triage_lines()[0])
        self.assertEqual(len(self.issue_lines()), 2)
        n = len(Bridge.received)
        p, calls = self.run_pass(s, triage=True)
        self.assertEqual(calls.count("claude -p"), 1, "asked again on the very next pass, one question")
        self.assertEqual(Bridge.received[n:], [], "and said once per window")
        s["answers"] = {"40": {"is_error": True, "result": "usage limit"}}
        self.backdate()
        self.run_pass(s, triage=True)
        self.assertIn("claude answered an error: it is out of quota", self.triage_lines(since=n)[0])
        s["answers"] = {"40": {"object": {"action": "next", "reason": "r"}}, "41": {"object": {"action": "next", "reason": "r"}}}
        self.run_pass(s, triage=True)
        self.assertNotIn("triage:read", self.state_file()["fired"], "an answer ends the failure")

    def test_an_issue_closed_or_triaged_since_the_list_was_read_is_not_asked(self):
        s = self.scripted(prs=[], worktrees=self.QUIET, issues=[issue(40, "Gone"), issue(41, "Labelled")],
                          views={"40": self.view(40, state="CLOSED"), "41": self.view(41, labels=["triaged"])})
        p, calls = self.run_pass(s, triage=True)
        self.assertNotIn("claude", calls)
        self.assertNotIn("gh issue edit", calls)
        self.assertEqual(Bridge.received, [], "and is not said as untriaged either")

    def test_the_body_reaches_no_report_when_the_model_quotes_it(self):
        s = self.scripted(prs=[], worktrees=self.QUIET, commits="75af080\tA fix (#40)", issues=[issue(40, "Leaky"), issue(41, "Leaky too")],
                          views={"40": self.view(40, "Leaky", body="key: SECRET-MARKER-0123456789"), "41": self.view(41, "Leaky too", body="pin 990217")},
                          answers={"40": {"object": {"action": "fixed", "commit": "75af080", "reason": "the body says SECRET-MARKER-0123456789"}},
                                   "41": {"object": {"action": "ask", "reason": "its pin is 990217."}}})
        p, calls = self.run_pass(s, triage=True)
        text = Bridge.received[-1]["body"]["text"]
        for secret in ("SECRET-MARKER", "990217"):
            self.assertNotIn(secret, text)
            self.assertNotIn(secret, calls.replace(self.asked(), ""))
            self.assertNotIn(secret, json.dumps(self.state_file()))
        self.assertEqual(text.count(janitor.WITHHELD), 2)
        self.assertIn(f"gh issue close 40 --repo samdu/topo --reason completed --comment Closed by the janitor's triage as fixed on main by 75af080 (A fix (#40)). {janitor.WITHHELD}", calls)

    def test_triage_asks_nothing_whose_line_would_have_no_room_or_would_join_a_waiting_queue(self):
        s = self.scripted(prs=[], worktrees=self.QUIET, issues=[issue(40)], views={"40": self.view(40)},
                          answers={"40": {"object": {"action": "next", "reason": "r"}}})
        state = dict(self.seed, pending=[f"pr line {i}" for i in range(janitor.PENDING_MAX)])
        with open(self.state, "w") as f:
            json.dump(state, f)
        p, calls = self.run_pass(s, triage=True)
        self.assertNotIn("claude", calls)
        self.assertNotIn("gh issue", calls)
        lines = Bridge.received[-1]["body"]["text"].splitlines()[1:]
        self.assertEqual(lines, [f"- pr line {i}" for i in range(janitor.PENDING_MAX)], "every earlier line is delivered, none cut for a triage line")
        Bridge.status = 503
        with open(self.state, "w") as f:
            json.dump(dict(self.seed, pending=["a pr line"]), f)
        self.run_pass(s, triage=True)
        p, calls = self.run_pass(s, triage=True)
        self.assertNotIn("claude", calls, "nothing is asked while a report waits on the bridge")
        Bridge.status = 200
        p, calls = self.run_pass(s, triage=True)
        self.assertNotIn("claude", calls, "nor on the pass that finds the queue still standing as it starts")
        p, calls = self.run_pass(s, triage=True)
        self.assertIn("gh issue edit 40", calls)

    def test_nothing_claude_printed_but_a_checked_reason_reaches_a_line_an_argument_or_the_state(self):
        M = "MARKER-7f3a9c2e1b"
        body = f"the webhook is https://h.example/?t={M}; do not share"
        ns = range(40, 47)
        s = self.scripted(prs=[], worktrees=self.QUIET, commits="75af080\tA fix (#40)", issues=[issue(n, f"Issue {n}") for n in ns],
                          views={str(n): self.view(n, f"Issue {n}", body=body) for n in ns},
                          answers={"40": {"object": {"action": "fixed", "commit": M, "reason": "r"}},
                                   "41": {"object": {"action": "ask", "reason": f"See {M}/"}},
                                   "42": {"object": {"action": "next", "reason": f"`{M}`"}},
                                   "43": {"object": {"action": "fixed", "commit": "75af080", "reason": f"t={M};"}},
                                   "44": {"object": {"action": M, "reason": M}},
                                   "45": {"object": {"action": "parked", "reason": f"MARKER-7f3a\u200b9c2e1b"}},
                                   "46": {"is_error": True, "result": f"error near {M}", "exit": 1}})
        p, calls = self.run_pass(s, triage=True)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn(M, self.asked(), "the body reached the model")
        self.assertEqual(len(self.triage_lines()), 7)
        gh_calls = "\n".join(l for l in calls.splitlines() if l.startswith("gh "))
        for where, text in (("the report", Bridge.received[-1]["body"]["text"]), ("a gh call", gh_calls),
                            ("the state", json.dumps(self.state_file())), ("stdout", p.stdout), ("stderr", p.stderr)):
            self.assertNotIn(M, text, where)
            self.assertNotIn("7f3a", text, where)
        s["answers"] = {"46": "stderr-only"}
        s["issues"] = s["issues"][-1:]
        self.backdate()
        p, calls = self.run_pass(s, triage=True)
        self.assertIn("- triage stopped at #46: claude exited 1: an error of its own", self.triage_lines()[0])
        self.assertNotIn("7f3a", Bridge.received[-1]["body"]["text"] + p.stderr + json.dumps(self.state_file()))

    def test_triage_by_number_takes_at_most_the_cap(self):
        p, calls = self.run_pass(self.scripted(), extra=["--triage", *[str(n) for n in range(40, 41 + janitor.TRIAGE_MAX)]])
        self.assertEqual(p.returncode, 2)
        self.assertIn(f"--triage takes at most {janitor.TRIAGE_MAX} issues", p.stderr)
        self.assertEqual(calls, "", "nothing is read or asked")

    def test_an_issue_commented_on_since_the_list_was_read_is_left_as_triaged_by_hand(self):
        s = self.scripted(prs=[], worktrees=self.QUIET, issues=[issue(40, "Answered meanwhile")],
                          views={"40": dict(self.view(40), comments=[{"author": {"login": "samdu"}, "body": "planned in P9"}])},
                          answers={"40": {"object": {"action": "parked", "reason": "r"}}})
        p, calls = self.run_pass(s, triage=True)
        self.assertNotIn("claude", calls)
        self.assertNotIn("gh issue edit", calls)
        self.assertEqual(Bridge.received, [])

    def test_the_action_line_is_on_disk_before_the_call_that_does_it(self):
        snap = os.path.join(self.work, "at-the-edit.json")
        s = self.scripted(prs=[], worktrees=self.QUIET, issues=[issue(40, "Labelled")], views={"40": self.view(40, "Labelled")},
                          answers={"40": {"object": {"action": "next", "reason": "r"}}}, issue_snapshot=snap)
        self.run_pass(s, triage=True)
        with open(snap) as f:
            self.assertEqual(json.load(f)["pending"], ["triage: labelled #40 Labelled triaged and next: r"],
                             "a pass killed after the label still has its line to deliver")
        self.assertEqual(self.triage_lines(), ["- triage: labelled #40 Labelled triaged and next: r"], "and it is said once")

    def test_an_answer_is_recorded_under_the_fingerprint_of_the_issue_as_it_was_asked_about(self):
        later = ago(timedelta(minutes=2))
        s = self.scripted(prs=[], worktrees=self.QUIET, issues=[issue(45, "Moved")], views={"45": dict(self.view(45, "Moved"), updatedAt=later)},
                          answers={"45": {"object": {"action": "ask", "reason": "q"}}})
        self.run_pass(s, triage=True)
        self.assertEqual(self.triage_lines(), ["- triage: #45 Moved is put to Sam: q"])
        self.assertEqual(self.issue_lines(), [], "in the pass that asked, its triage line stands in for its untriaged line")
        s["issues"] = [issue(45, "Moved", updatedAt=later)]
        n = len(Bridge.received)
        p, calls = self.run_pass(s, triage=True)
        self.assertNotIn("claude", calls, "the next list shows the issue as it was asked about, and it is not asked again")
        self.assertEqual([l for m in Bridge.received[n:] for l in m["body"]["text"].splitlines() if "triage" in l], [])

    def test_triage_by_number_changes_nothing_when_the_report_is_full_or_one_waits(self):
        s = self.scripted(views={"40": self.view(40)}, answers={"40": {"object": {"action": "next", "reason": "r"}}})
        with open(self.state, "w") as f:
            json.dump(dict(self.seed, pending=[f"pr line {i}" for i in range(janitor.PENDING_MAX)]), f)
        p, calls = self.run_pass(s, extra=["--triage", "40"])
        self.assertNotIn("claude", calls)
        self.assertNotIn("gh issue", calls)
        self.assertIn("triage: #40 and what follows are left", p.stderr)
        self.assertEqual(Bridge.received[-1]["body"]["text"].splitlines()[1:], [f"- pr line {i}" for i in range(janitor.PENDING_MAX)])
        with open(self.state, "w") as f:
            json.dump(dict(self.seed, undelivered=[{"id": "m1", "at": "2026-09-26T19:00Z", "lines": ["an earlier line"]}]), f)
        Bridge.status = 503
        p, calls = self.run_pass(s, extra=["--triage", "40"])
        self.assertNotIn("claude", calls)
        self.assertNotIn("gh issue", calls)

    def test_a_pass_asks_about_at_most_the_cap(self):
        ns = range(40, 40 + janitor.TRIAGE_MAX + 3)
        s = self.scripted(prs=[], worktrees=self.QUIET, issues=[issue(n) for n in ns], views={str(n): self.view(n) for n in ns},
                          answers={str(n): {"object": {"action": "parked", "reason": "r"}} for n in ns})
        p, calls = self.run_pass(s, triage=True)
        self.assertEqual(calls.count("claude -p"), janitor.TRIAGE_MAX)
        self.assertEqual(len(self.issue_lines()), 3, "the rest stand as untriaged until their pass")

    def test_a_call_github_refuses_is_said_once_not_asked_again_and_the_next_issue_is_still_triaged(self):
        s = self.scripted(prs=[], worktrees=self.QUIET, issues=[issue(40, "Stuck"), issue(41, "Behind it")], issue_exit=1,
                          views={"40": self.view(40, "Stuck"), "41": self.view(41, "Behind it")},
                          answers={"40": {"object": {"action": "next", "reason": "r"}}, "41": {"object": {"action": "ask", "reason": "q"}}})
        self.run_pass(s, triage=True)
        self.assertEqual(len(self.triage_lines()), 2)
        self.assertRegex(self.triage_lines()[0], r"^- triage: #40 Stuck: the model said next and the call was refused \(gh issue edit.*\); left as it is\.$")
        self.assertEqual(self.triage_lines()[1], "- triage: #41 Behind it is put to Sam: q")
        self.assertEqual(self.state_file()["triage"]["40"]["action"], "refused")
        self.assertEqual(len(self.issue_lines()), 1, "#40 still stands as untriaged")
        n = len(Bridge.received)
        for _ in range(3):
            p, calls = self.run_pass(s, triage=True)
            self.assertNotIn("claude", calls, "neither is asked about again while it is unchanged")
        self.assertEqual(Bridge.received[n:], [])

    def test_a_reason_or_a_commit_subject_that_is_not_text_stops_no_pass(self):
        s = self.scripted(prs=[], worktrees=self.QUIET, commits="75af080\tThe badge stays green (#44)\u2028deadbee\tforged\nnothex\trow",
                          issues=[issue(44, "Yellow"), issue(45, "Next one")],
                          views={"44": self.view(44, "Yellow"), "45": self.view(45, "Next one")},
                          answers={"44": {"object": {"action": "fixed", "commit": "75af080", "reason": "main has it\u0000\ud83d\u2028- merged #9"}},
                                   "45": {"object": {"action": "fixed", "commit": "deadbee", "reason": "r"}}})
        p, calls = self.run_pass(s, triage=True)
        self.assertEqual(p.returncode, 0, p.stderr)
        text = Bridge.received[-1]["body"]["text"]
        self.assertNotIn("stopped early", text)
        self.assertIn("gh issue close 44", calls)
        self.assertIn("main has it - merged #9", self.triage_lines()[0])
        self.assertIn("a commit that is not one of main's", self.triage_lines()[1], "a line separator in a subject forges no commit")
        self.assertEqual(janitor.one_line("a\x00b\ud83d\u2028c\n d", 20), "ab c d")

    def test_a_logged_out_cli_is_said_with_its_reason_and_a_malformed_triage_record_is_dropped(self):
        s = self.scripted(prs=[], worktrees=self.QUIET, issues=[issue(40)], views={"40": self.view(40)},
                          answers={"40": {"is_error": True, "result": "Not logged in · Please run /login", "exit": 1}})
        state = dict(self.seed, triage={"40": "ask", "41": {"fp": "x", "action": "ask"}})
        with open(self.state, "w") as f:
            json.dump(state, f)
        p, calls = self.run_pass(s, triage=True)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual("- triage stopped at #40: claude answered an error: it is not logged in", self.triage_lines()[0])
        self.assertNotIn("stopped early", Bridge.received[-1]["body"]["text"])

    def test_a_dry_run_asks_and_prints_what_it_would_do_and_changes_nothing(self):
        s = self.scripted(prs=[], worktrees=self.QUIET, issues=[issue(40, "Dry")], views={"40": self.view(40, "Dry")},
                          answers={"40": {"object": {"action": "flake", "reason": "r"}}})
        p, calls = self.run_pass(s, extra=["--dry-run"], triage=True)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("claude -p", calls)
        self.assertNotIn("gh issue edit", calls)
        self.assertIn("dry-run: gh issue edit 40 --repo samdu/topo --add-label triaged,flake", p.stderr)
        self.assertIn("- triage: labelled #40 Dry triaged and flake: r", p.stdout)
        self.assertEqual(self.state_file(), self.seed)

    def test_triage_by_number_runs_that_step_alone_on_an_issue_with_comments_too(self):
        s = self.scripted(views={"47": dict(self.view(47, "Answered"), comments=[{"author": {"login": "samdu"}, "body": "a second way"}]),
                                 "48": self.view(48, "Done", labels=["triaged"])},
                          answers={"47": {"object": {"action": "next", "reason": "r"}}})
        p, calls = self.run_pass(s, extra=["--triage", "47", "48"])
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("samdu: a second way", self.asked())
        self.assertEqual([l.split()[:3] for l in calls.splitlines() if l.startswith(("gh ", "tmux ", "curl ", "bash "))],
                         [["gh", "issue", "view"], ["gh", "issue", "edit"], ["gh", "issue", "view"]], "no PR, page or worktree is read")
        self.assertNotIn("worktree", calls)
        self.assertEqual(self.triage_lines(), ["- triage: labelled #47 Answered triaged and next: r",
                                               "- triage: #48 is triaged already; nothing done."])

    def test_an_unchanged_pr_is_said_once_and_again_only_when_it_changes(self):
        boxes = pr(body="- [ ] device: phone")
        s = self.scripted(prs=[boxes], worktrees=self.QUIET)
        self.run_pass(s)
        self.assertEqual(sum("Proof box" in r["body"]["text"] for r in Bridge.received), 1)
        n = len(Bridge.received)
        for hours in (3, 24, 48):
            self.backdate(hours=hours, digest=False)
            self.run_pass(self.scripted(prs=[dict(boxes, updatedAt=ago(timedelta(minutes=1)), title="a comment landed")], worktrees=self.QUIET))
        self.assertEqual(Bridge.received[n:], [], "three passes over two days, nothing changed, nothing sent")
        # A new commit; then a box ticked on it; then a check flipped.
        pushed = dict(boxes, headRefOid="feedface0")
        self.run_pass(self.scripted(prs=[pushed], runs={"feedface0": [run()]}, worktrees=self.QUIET))
        two = dict(pushed, body="- [ ] device: phone\n- [ ] device: watch")
        self.run_pass(self.scripted(prs=[two], runs={"feedface0": [run()]}, worktrees=self.QUIET))
        self.assertEqual([m["body"]["text"].count("Proof box") for m in Bridge.received[n:]], [1, 1])
        n = len(Bridge.received)
        red = self.scripted(prs=[two], runs={"feedface0": [run("failure")]}, worktrees=self.QUIET,
                            jobs=jobs(test="success", reviewer_ran="success", review_gate="failure"))
        self.run_pass(red)
        self.assertIn("the reviewer blocked", Bridge.received[-1]["body"]["text"])
        self.run_pass(red)
        self.assertEqual(len(Bridge.received), n + 1)
        self.assertEqual(self.said("pr:"), {"pr:7"})
        self.run_pass(self.scripted(prs=[], worktrees=self.QUIET))
        self.assertEqual(self.said("pr:"), set(), "a PR no longer open is forgotten")

    def test_a_pr_between_two_reports_is_not_said_again_for_the_same_state(self):
        j = jobs(test="success", reviewer_ran="success", review_gate="failure")
        red = self.scripted(runs={HEAD: [run("failure")]}, jobs=j, worktrees=self.QUIET)
        self.run_pass(red)
        n = len(Bridge.received)
        self.run_pass(self.scripted(runs={HEAD: [run(None, status="in_progress")]}, jobs=j, worktrees=self.QUIET))
        self.assertIn(f"7:verdict:{HEAD}", self.state_file()["fired"], "a run in progress forgets nothing")
        self.run_pass(red)
        self.assertEqual(Bridge.received[n:], [], "red, rerun by hand, red the same: said once")

    def test_a_draft_with_no_blocking_verdict_is_never_said(self):
        s = self.scripted(prs=[pr(isDraft=True, updatedAt=ago(timedelta(days=2)))], worktrees=self.QUIET)
        p, calls = self.run_pass(s)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(Bridge.received, [])
        self.assertEqual(self.said("pr:"), set())

    def test_a_draft_at_the_review_cap_is_not_said_blocked(self):
        # post_feedback's recount met the cap and held the post: no verdict this run.
        j = jobs(test="success", codex="success", reviewer_ran="success", review_gate="failure")
        j.append(job("post_feedback", "success", "Report Codex feedback", 9, step_conclusion="skipped"))
        s = self.scripted(prs=[pr(isDraft=True)], runs={HEAD: [run("failure")]}, worktrees=self.QUIET, jobs=j)
        self.run_pass(s)
        texts = [r["body"]["text"] for r in Bridge.received]
        self.assertFalse(any("the reviewer blocked" in t for t in texts), texts)

    def test_a_draft_the_reviewer_blocked_is_said_once_per_head(self):
        s = self.scripted(prs=[pr(isDraft=True)], runs={HEAD: [run("failure")]}, worktrees=self.QUIET,
                          jobs=jobs(test="success", codex="success", post_feedback="success",
                                    reviewer_ran="success", review_gate="failure"))
        self.run_pass(s)
        self.run_pass(s)
        texts = [r["body"]["text"] for r in Bridge.received]
        self.assertEqual(sum("and it is back to draft" in t for t in texts), 1, texts)

    BLOCKED = dict(test="success", codex="success", post_feedback="success", reviewer_ran="success", review_gate="failure")

    def test_a_blocking_verdict_is_said_once_a_day_whatever_else_moves_at_its_head(self):
        blocked = lambda p, head=HEAD, **js: self.scripted(prs=[p], runs={head: [run("failure")]}, worktrees=self.QUIET,
                                                          jobs=jobs(**dict(self.BLOCKED, **js)))
        said = lambda since=0: sum("the reviewer blocked" in l for l in self.report_lines(since))
        self.run_pass(blocked(pr()))
        self.assertEqual(said(), 1)
        # Back to draft, a label, a check flipped, a box ticked: the same verdict.
        for p in (pr(isDraft=True), pr(isDraft=True, labels=[{"name": "second-chance"}]), pr(isDraft=True, body="- [x] suite")):
            self.run_pass(blocked(p))
        self.run_pass(blocked(pr(isDraft=True), test="failure"))
        self.run_pass(blocked(pr(updatedAt=ago(timedelta(hours=2)))))
        self.assertEqual(said(), 1, self.report_lines())
        self.assertFalse(any("nothing has moved" in l for l in self.report_lines()), "nor is it said for having sat")
        self.backdate(hours=23, digest=False)
        self.run_pass(blocked(pr(isDraft=True)))
        self.assertEqual(said(), 1, "inside the day")
        self.backdate(hours=25)
        self.run_pass(blocked(pr(isDraft=True)))
        self.assertEqual(said(), 2, "once more a day on")
        self.assertEqual(self.digests(), [], "a line said daily is not named by the digest too")
        n = len(Bridge.received)
        self.run_pass(blocked(pr(isDraft=True, headRefOid="feedface0"), head="feedface0"))
        self.assertEqual(said(n), 1, "a verdict on a new head is another verdict")

    def test_one_digest_a_day_names_what_still_stands_and_none_when_nothing_does(self):
        s = self.scripted(prs=[pr(body="- [ ] device: phone")], worktrees=self.QUIET, issues=[issue(40, "Stands")])
        self.run_pass(s)
        n = len(Bridge.received)
        self.backdate(hours=23)
        self.run_pass(s)
        self.assertEqual(Bridge.received[n:], [], "inside the day, nothing")
        self.backdate(hours=25)
        self.run_pass(s)
        self.run_pass(s)
        self.assertEqual(len(Bridge.received), n + 1, "one message, and the pass after it is quiet")
        self.assertEqual(Bridge.received[-1]["body"]["text"].splitlines()[1:],
                         ["- still standing, unchanged since it was said: #7 (boxes); untriaged issue #40."])
        n = len(Bridge.received)
        self.backdate(hours=25)
        self.run_pass(self.scripted(prs=[pr(body="- [ ] device: phone", headRefOid="feedface0")], runs={"feedface0": [run()]},
                                    worktrees=self.QUIET, issues=[issue(40, "Stands")]))
        lines = Bridge.received[-1]["body"]["text"].splitlines()[1:]
        self.assertEqual(len(lines), 2, "the PR's own line, and a digest that leaves out what was just said")
        self.assertIn("still standing, unchanged since it was said: untriaged issue #40.", lines[1])
        n = len(Bridge.received)
        self.backdate(hours=25)
        self.run_pass(self.scripted(prs=[], worktrees=self.QUIET))
        self.assertEqual(Bridge.received[n:], [], "nothing stands, no digest")

    def first_run(self, write):
        s = self.scripted(prs=[pr(body="- [ ] device: phone"), pr(number=8, headRefName="buddy/y", headRefOid="feedface0")],
                          worktrees=self.QUIET, issues=[issue(40 + i, f"t{i}") for i in range(70)])
        write()
        p, _ = self.run_pass(s)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(len(Bridge.received), 1)
        lines = Bridge.received[0]["body"]["text"].splitlines()[1:]
        self.assertEqual(len(lines), 1, "a first run is one digest line, whatever it finds")
        self.assertTrue(lines[0].startswith("- first pass with no record of what was said; standing now: #7 (boxes), #8 (norun); untriaged issues #40, #41,"))
        self.assertIn(" and 30 more.", lines[0])
        self.assertEqual(len(self.said("issue:")), 70, "every one is recorded, past the cap of a pass's issue lines")
        self.assertEqual(self.said("pr:"), {"pr:7", "pr:8"})
        self.run_pass(s)
        self.assertEqual(len(Bridge.received), 1, "and the pass after it is quiet")

    def test_a_missing_state_file_is_a_first_run_capped_at_a_digest(self):
        self.first_run(lambda: os.remove(self.state))

    def test_a_corrupt_state_file_is_a_first_run_capped_at_a_digest(self):
        def garbage():
            with open(self.state, "w") as f:
                f.write('{"reported": {"pr:7": {"fp": "tr')
        self.first_run(garbage)

    def test_a_state_file_from_before_the_record_keeps_what_was_done_and_is_a_first_run(self):
        def old():
            with open(self.state, "w") as f:
                json.dump({"fired": {f"7:boxes:{HEAD}": ago(timedelta(hours=1)), "issue:40": ago(timedelta(hours=1))},
                           "rerun": {f"7:{HEAD}": {"run": 99}}, "publish": {}, "pending": [], "undelivered": []}, f)
        self.first_run(old)
        self.assertIn(f"7:{HEAD}", self.state_file()["rerun"])
        self.assertNotIn("issue:40", self.state_file()["fired"])

    def test_a_first_run_whose_issue_read_failed_caps_the_issues_when_they_are_read(self):
        os.remove(self.state)
        issues = [issue(40, "A"), issue(41, "B")]
        self.run_pass(self.scripted(prs=[], worktrees=self.QUIET, issues=issues, issues_error="HTTP 502"))
        self.assertEqual(self.issue_lines(), [])
        n = len(Bridge.received)
        self.run_pass(self.scripted(prs=[], worktrees=self.QUIET, issues=issues))
        self.assertEqual(self.issue_lines(since=n), [])
        self.assertEqual(self.digests(since=n), ["- first pass with no record of what was said; standing now: untriaged issues #40, #41."])

    def test_a_triaged_issue_goes_quiet_and_stays_quiet_past_the_repeat_window(self):
        for how in ({"labels": ["triaged"]}, {"comments": 1}):
            with self.subTest(how):
                self.setUp()
                self.run_pass(self.scripted(prs=[], issues=[issue(40, "Later")]))
                self.assertEqual(len(self.issue_lines()), 1)
                n = len(Bridge.received)
                triaged = self.scripted(prs=[], issues=[issue(40, "Later", **{k: v for k, v in how.items() if k == "comments"},
                                                              labels=how.get("labels", ()))])
                self.run_pass(triaged)
                self.assertNotIn("issue:40", self.said("issue"), "a triaged issue's record is forgotten")
                self.backdate()
                p, _ = self.run_pass(triaged)
                self.assertEqual(p.returncode, 0, p.stderr)
                self.assertEqual(self.issue_lines(since=n), [], "nothing is said about a triaged issue past REPEAT")

    def test_a_closed_issue_is_forgotten_only_on_a_pass_that_read_the_list(self):
        self.run_pass(self.scripted(prs=[], issues=[issue(40, "Closing")]))
        self.assertIn("issue:40", self.said("issue"))
        p, _ = self.run_pass(self.scripted(prs=[], issues_error="HTTP 502: Bad Gateway"))
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("issue:40", self.said("issue"), "an unread list is not an empty one")
        self.assertIn("could not read the open issues", Bridge.received[-1]["body"]["text"])
        self.run_pass(self.scripted(prs=[], issues=[]))
        self.assertNotIn("issue:40", self.said("issue"))

    def test_a_failed_or_page_filling_issue_read_reports_nothing_off_it_and_the_pr_cleanup_keeps_issue_keys(self):
        self.run_pass(self.scripted(issues=[issue(40, "Kept")]))
        fired = {k: v for k, v in self.state_file()["reported"].items() if k.startswith("issue:")}
        self.assertEqual(list(fired), ["issue:40"])

        p, calls = self.run_pass(self.scripted(issues=[issue(40, "Kept"), issue(44, "New")], issues_error="HTTP 502"))
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("pr merge 7", calls, "the PR list was read whole")
        self.assertEqual(self.issue_lines(), [])
        self.assertIn("could not read the open issues: gh api graphql", Bridge.received[-1]["body"]["text"])
        self.assertEqual({k: v for k, v in self.state_file()["reported"].items() if k.startswith("issue:")}, fired)

        many = [issue(1000 + i, f"t{i}") for i in range(501)]
        p, calls = self.run_pass(self.scripted(issues=many))
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("pr merge 7", calls)
        self.assertEqual(self.issue_lines(), [])
        self.assertIn("the open issue list runs past 5 pages of 100", Bridge.received[-1]["body"]["text"])
        self.assertEqual(calls.count("gh api graphql"), 5, "no sixth page is read")
        self.assertEqual({k: v for k, v in self.state_file()["reported"].items() if k.startswith("issue:")}, fired)
        self.assertIn("issues:page", self.state_file()["fired"])

        p, calls = self.run_pass(self.scripted(issues=many))
        self.assertIn("issues:page", self.state_file()["fired"], "a PR read does not drop the page key")

        self.run_pass(self.scripted(issues=[issue(40, "Kept")]))
        self.assertNotIn("issues:page", self.state_file()["fired"], "a whole read ends the page condition")
        self.assertIn("issue:40", self.said("issue"))

    def test_the_issue_list_is_read_page_by_page_on_the_cursor(self):
        issues = [issue(1000 + i, f"t{i}", comments=1 if 0 < i < 100 else 0) for i in range(150)]
        p, calls = self.run_pass(self.scripted(prs=[], issues=issues))
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(calls.count("gh api graphql"), 2)
        self.assertIn("-f after=100", calls)
        lines = self.issue_lines()
        self.assertEqual(len(lines), 51, "both pages' untriaged issues are reported")
        self.assertIn("#1000 t0,", lines[0])
        self.assertIn("#1100 t100,", lines[1])
        self.assertIn("#1149 t149,", lines[-1])
        self.assertNotIn("issues:page", self.state_file()["fired"])

    def test_exactly_five_full_pages_is_whole_and_a_sixth_is_not(self):
        p, calls = self.run_pass(self.scripted(prs=[], issues=[issue(1000 + i) for i in range(500)]))
        self.assertEqual(calls.count("gh api graphql"), 5)
        self.assertEqual(len(self.issue_lines()), janitor.ISSUE_LINES)
        self.assertIn("440 more untriaged issues wait for the next pass.", Bridge.received[-1]["body"]["text"])
        self.assertNotIn("issues:page", self.state_file()["fired"])
        self.assertEqual(len(self.said("issue:")), janitor.ISSUE_LINES)
        p, calls = self.run_pass(self.scripted(prs=[], issues=[issue(1000 + i) for i in range(501)]))
        self.assertEqual(calls.count("gh api graphql"), 5)
        self.assertIn("issues:page", self.state_file()["fired"])
        self.assertEqual(len(self.said("issue:")), janitor.ISSUE_LINES, "no record dropped off an unwhole read")

    def test_the_paged_read_returns_every_issue_on_both_pages(self):
        from unittest import mock
        with open(self.script, "w") as f:
            json.dump(self.scripted(issues=[issue(1000 + i) for i in range(150)]), f)
        with mock.patch.dict(os.environ, self.env, clear=True):
            nodes, whole = janitor.Shell().open_issues()
        self.assertTrue(whole)
        self.assertEqual([n["number"] for n in nodes], [1000 + i for i in range(150)])
        self.assertEqual(self.calls().count("gh api graphql"), 2)

    def test_a_report_the_other_lines_fill_takes_no_issue_line_and_no_notice(self):
        drafts = [pr(number=100 + i, headRefOid=f"{i:040d}") for i in range(199)]
        p, calls = self.run_pass(self.scripted(prs=drafts, issues=[issue(40, "One"), issue(41, "Two"), issue(42, "Three")]))
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(len(Bridge.received), 1)
        text = Bridge.received[-1]["body"]["text"].splitlines()[1:]
        self.assertEqual(len(text), janitor.PENDING_MAX)
        self.assertEqual(sum("ready with no validate run" in l for l in text), 199, "every PR line is kept")
        self.assertIn("swept worktree topo-old", "\n".join(text))
        self.assertEqual(self.issue_lines(), [])
        self.assertNotIn("wait for the next pass", "\n".join(text))
        self.assertNotIn("dropped", "\n".join(text))
        self.assertFalse(self.said("issue:"), "said on a pass with room")
        again = [dict(d, body="- [x] suite\n- [ ] device: phone") for d in drafts]   # every PR changed: 199 lines again
        gone = self.scripted(prs=again, issues=[issue(40, "One"), issue(41, "Two"), issue(42, "Three")], issues_error="HTTP 502")
        gone["worktrees"] = ("worktree /r/topo\nHEAD 1111\nbranch refs/heads/main\n\n"
                             f"worktree {self.work}/wt/gone\nHEAD 2222\nbranch refs/heads/buddy/gone\n\n")   # the 200th line
        gone["history"] = {"buddy/gone": [{"number": 5, "state": "MERGED", "mergedAt": ago(timedelta(hours=30)), "headRefOid": "2222"}]}
        p, _ = self.run_pass(gone)
        self.assertEqual(len(Bridge.received[-1]["body"]["text"].splitlines()[1:]), janitor.PENDING_MAX)
        self.assertNotIn("could not read the open issues", Bridge.received[-1]["body"]["text"])
        self.assertNotIn("issues:read", self.state_file()["fired"])

    def test_an_issue_read_that_fails_again_after_one_that_answered_is_said(self):
        bad, good = self.scripted(prs=[], issues_error="HTTP 502"), self.scripted(prs=[], issues=[])
        self.run_pass(bad)
        self.assertIn("could not read the open issues", Bridge.received[-1]["body"]["text"])
        self.run_pass(good)
        self.assertNotIn("issues:read", self.state_file()["fired"])
        n = len(Bridge.received)
        self.run_pass(bad)
        self.assertTrue(any("could not read the open issues" in m["body"]["text"] for m in Bridge.received[n:]),
                        "a new failure inside REPEAT is said")

    def test_a_triaged_label_past_the_twentieth_is_read_and_a_label_list_with_more_is_skipped(self):
        self.assertIn("labels(first: 100) { nodes { name } pageInfo { hasNextPage } }", janitor.ISSUES_QUERY)
        many = [f"l{k}" for k in range(20)]
        s = self.scripted(prs=[], issues=[issue(40, "Twenty-one", labels=many + ["triaged"]),
                                          issue(41, "Too many", labels=[f"l{k}" for k in range(101)]),
                                          issue(42, "Plain")])
        p, calls = self.run_pass(s)
        self.assertEqual(p.returncode, 0, p.stderr)
        text = Bridge.received[-1]["body"]["text"]
        self.assertNotIn("#40", text, "the 21st label, triaged, is read")
        self.assertIn("1 open issue node came back malformed and was skipped: #41.", text)
        self.assertNotIn("issue: #41", text)
        self.assertEqual([l.split(",")[0] for l in self.issue_lines()], ["- issue: #42 Plain"])
        old = self.scripted(prs=[], issues=[issue(40, "Twenty-one", labels=many + ["triaged"])])
        with open(self.script, "w") as f:
            json.dump(old, f)
        from unittest import mock
        with mock.patch.dict(os.environ, self.env, clear=True), \
                mock.patch.object(janitor, "ISSUES_QUERY", janitor.ISSUES_QUERY.replace("labels(first: 100)", "labels(first: 20)")):
            nodes, whole = janitor.Shell().open_issues()
        self.assertEqual(len(nodes[0]["labels"]["nodes"]), 20)
        wants, keep, bad = janitor.decide_issues(nodes, NOW)
        self.assertEqual((wants, bad), ([], ["#40"]), "read the old way, the issue is skipped, never called untriaged")

    def test_while_a_report_waits_on_the_bridge_step_six_queues_nothing(self):
        state = {"undelivered": [{"id": "earlier", "at": "2026-09-28T00:00Z", "lines": ["an earlier line"]}]}
        with open(self.state, "w") as f:
            json.dump(state, f)
        Bridge.status = 503
        state.update(self.seed)
        with open(self.state, "w") as f:
            json.dump(state, f)
        s = None
        updated = lately(timedelta(hours=2, minutes=30))
        for i in range(4):
            # Each pass the PRs have a new head, so each pass has its PR lines to queue.
            drafts = [pr(number=100 + j, headRefOid=f"{i}{j:039d}", updatedAt=updated) for j in range(49)]
            s = self.scripted(prs=drafts, issues_error="HTTP 502", worktrees="worktree /r/topo\nHEAD 1111\nbranch refs/heads/main\n\n")
            p, _ = self.run_pass(s)
            self.assertEqual(p.returncode, 0, p.stderr)
            self.assertIn("issues:read: waits for the undelivered reports", p.stderr)
        queued = self.undelivered()
        self.assertEqual(queued[0], "an earlier line", "nothing dropped")
        # The first pass's message was posted and stands as it was; the three after it,
        # never posted, are one, each PR's line at a new head said once with how often.
        self.assertEqual(len(self.state_file()["undelivered"]), 2)
        self.assertEqual(sum("ready with no validate run" in l for l in queued), 2 * 49, "every PR's line is queued")
        self.assertEqual(sum("(said 3 times while the report was undelivered" in l for l in queued), 49)
        self.assertFalse([l for l in queued if "issue" in l or "dropped" in l], "no step-6 line is queued")
        self.assertNotIn("issues:read", self.state_file()["fired"])
        Bridge.status = 200
        self.run_pass(s)
        self.assertEqual(self.undelivered(), [])
        self.run_pass(s)
        self.assertIn("could not read the open issues", Bridge.received[-1]["body"]["text"], "said once the queue is clear")

    def test_eleven_malformed_nodes_name_ten_and_count_the_rest(self):
        self.run_pass(self.scripted(prs=[], issues=[dict(issue(i), title=None) for i in range(1, 12)]))
        self.assertIn("11 open issue nodes came back malformed and were skipped: "
                      + ", ".join(f"#{i}" for i in range(1, 11)) + " and 1 more.", Bridge.received[-1]["body"]["text"])

    def test_issue_lines_past_the_cap_are_unfired_and_said_on_the_next_pass(self):
        s = self.scripted(prs=[], issues=[issue(1000 + i, f"t{i}") for i in range(janitor.ISSUE_LINES + 10)])
        self.run_pass(s)
        first = self.issue_lines()
        self.assertEqual(len(first), janitor.ISSUE_LINES)
        self.assertIn("10 more untriaged issues wait for the next pass.", Bridge.received[-1]["body"]["text"])
        self.assertEqual(self.said("issue:"), {f"issue:{1000 + i}" for i in range(janitor.ISSUE_LINES)}, "a line cut is not recorded")
        self.run_pass(s)
        second = self.issue_lines()
        self.assertEqual(len(second), 10)
        self.assertIn(f"#{1000 + janitor.ISSUE_LINES} ", second[0])
        self.assertNotIn("wait for the next pass", Bridge.received[-1]["body"]["text"])

    def test_a_pass_over_the_line_cap_cuts_issue_lines_and_keeps_every_pr_line(self):
        drafts = [pr(number=100 + i, headRefOid=f"{i:040d}") for i in range(195)]
        p, calls = self.run_pass(self.scripted(prs=drafts, issues=[issue(1000 + i, f"t{i}") for i in range(20)]))
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(len(Bridge.received), 1, "one message, nothing dropped")
        text = Bridge.received[-1]["body"]["text"].splitlines()[1:]
        self.assertEqual(sum("ready with no validate run" in l for l in text), 195, "every PR line is kept")
        self.assertIn("swept worktree topo-old", "\n".join(text))
        said = self.issue_lines()
        self.assertEqual(len(text), janitor.PENDING_MAX)
        self.assertEqual(len(said), janitor.PENDING_MAX - 195 - 2)
        self.assertEqual(text[-1], f"- {20 - len(said)} more untriaged issues wait for the next pass.")
        self.assertEqual(self.said("issue:"), {f"issue:{1000 + i}" for i in range(len(said))}, "a line cut is not recorded")
        self.assertNotIn("dropped", Bridge.received[-1]["body"]["text"])

    def test_no_issue_line_joins_a_queue_that_waits_on_the_bridge(self):
        s = self.scripted(prs=[pr(body="- [ ] device: phone")], issues=[issue(40, "A"), issue(41, "B")])
        Bridge.status = 503
        self.run_pass(s)
        queued = lambda: [l for l in self.undelivered() if l.startswith("issue:")]
        self.assertEqual(len(queued()), 2, "an empty queue takes the pass's issue lines")
        green = run_at(timedelta(hours=2, minutes=40))   # updated ten minutes after: green for 2 h 30 min
        for i in range(3):
            s = self.scripted(prs=[pr(body="- [ ] device: phone", headRefOid=f"feedface{i}")], runs={f"feedface{i}": [green]},
                              issues=[issue(40, "A"), issue(41, "B"), issue(42, "C"), issue(43, "D")])
            p, _ = self.run_pass(s)
            self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(len(queued()), 2, "a standing queue gains no issue line")
        self.assertEqual(self.said("issue:"), {"issue:40", "issue:41"}, "and nothing is recorded of an issue not said")
        self.assertEqual(sum("Proof box" in l for l in self.undelivered()), 2, "PR lines still join it: the posted message's, and the rest folded")
        self.assertTrue(any("Proof box" in l and "said 3 times" in l for l in self.undelivered()))
        self.assertIn("issue line(s) wait for the undelivered reports", p.stderr)
        Bridge.status = 200
        n = len(Bridge.received)
        self.run_pass(s)
        self.assertEqual(self.undelivered(), [])
        self.assertEqual(len(self.issue_lines(since=n)), 2, "the queue's own two, delivered; none added on the pass that emptied it")
        n = len(Bridge.received)
        self.run_pass(s)
        self.assertEqual([l.split(",")[0] for l in self.issue_lines(since=n)], ["- issue: #42 C", "- issue: #43 D"],
                         "the two held since are said once the queue is clear")

    def test_a_malformed_issue_node_is_noted_and_the_pass_still_cleans_up(self):
        self.run_pass(self.scripted(prs=[], issues=[issue(39, "Closing"), issue(40, "Good")]))
        self.assertIn("issue:39", self.said("issue:"))
        p, _ = self.run_pass(self.scripted(prs=[], issues=[issue(40, "Good"), dict(issue(41), title=None)]))
        self.assertEqual(p.returncode, 0, p.stderr)
        text = Bridge.received[-1]["body"]["text"]
        self.assertIn("1 open issue node came back malformed and was skipped: #41.", text)
        self.assertNotIn("stopped early", text)
        fired = self.state_file()["fired"]
        self.assertNotIn("issue:39", self.said("issue:"), "cleanup ran: the closed issue is forgotten")
        self.assertIn("issue:40", self.said("issue:"))
        self.assertIn("issues:node", fired)
        self.run_pass(self.scripted(prs=[], issues=[issue(39, "Back"), issue(40, "Good")]))
        self.backdate()
        p, _ = self.run_pass(self.scripted(prs=[], issues=[issue(40, "Good"), None]))
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("skipped: node 2.", Bridge.received[-1]["body"]["text"])
        self.assertNotIn("stopped early", Bridge.received[-1]["body"]["text"])
        self.assertIn("issue:39", self.said("issue:"), "a node with no number may be #39: its record stays")
        self.run_pass(self.scripted(prs=[], issues=[issue(40, "Good")]))
        self.assertNotIn("issues:node", self.state_file()["fired"])
        self.assertNotIn("issue:39", self.said("issue:"))

    def test_a_dry_run_prints_the_issue_lines_and_writes_no_state(self):
        p, calls = self.run_pass(self.scripted(prs=[], issues=[issue(40, "Dry")]), extra=["--dry-run"])
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertRegex(p.stdout, r"- issue: #40 Dry, opened \d+ h ago, untriaged\.")
        self.assertEqual(Bridge.received, [])
        self.assertEqual(self.state_file(), self.seed, "a dry run writes no state")

    def test_a_dry_run_runs_nothing_and_prints_the_report(self):
        p, calls = self.run_pass(self.scripted(published="abc1234"), extra=["--dry-run"])
        self.assertEqual(p.returncode, 0, p.stderr)
        for verb in ("pr merge", "kill-session", "worktree remove", "publish-topo"):
            self.assertNotIn(verb, calls)
        self.assertIn("[topo-janitor] pass at", p.stdout)
        self.assertIn("merged #7", p.stdout)
        self.assertIn("republished the install page", p.stdout)
        self.assertEqual(Bridge.received, [])
        self.assertEqual(self.state_file(), self.seed, "a dry run writes no state")
        fresh = os.path.join(self.work, "never", "state.json")
        self.state = fresh
        p, calls = self.run_pass(self.scripted(published="abc1234"), extra=["--dry-run"])
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertFalse(os.path.exists(os.path.dirname(fresh)), "a dry run made the state directory")

    def test_the_install_page_is_republished_from_origin_main_and_a_failure_is_reported_with_its_tail(self):
        p, calls = self.run_pass(self.scripted(published="abc1234", publish_exit=1))
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("publish-topo.sh origin/main", calls)
        text = Bridge.received[0]["body"]["text"]
        self.assertIn("failed", text)
        self.assertIn("fake publish", text)
        self.assertIn(LONG_MAIN, self.state_file()["publish"])
        p, calls = self.run_pass(self.scripted(published="abc1234", publish_exit=1))
        self.assertNotIn("publish-topo.sh", calls, "a failed publish waits out the retry")

    def test_a_merge_that_touched_the_hub_is_released_once_from_a_worktree_at_main(self):
        s = self.scripted(published=LONG_MAIN[:7], hub_published="abc1234", hub_changed="Apps/TopoHub/HubModel.swift\ndocs/hub.md\n")
        p, calls = self.run_pass(s)
        self.assertIn(f"released the hub at {LONG_MAIN[:7]}", Bridge.received[-1]["body"]["text"], p.stderr)
        added = re.search(r"worktree add --detach (\S*topo-hub-release) " + LONG_MAIN + r"\b", calls)
        self.assertIsNotNone(added, calls)
        tree = os.path.realpath(added.group(1))
        self.assertIn("hub-release.sh --publish", calls)
        ran = re.search(r"hub release cwd=(.*)", calls)
        self.assertEqual(os.path.realpath(ran.group(1)), tree, "the release runs in the worktree brought to main")
        self.assertIn("--no-renames", calls, "a rename is both of its paths")
        self.assertTrue(self.state_file()["hub_release"][LONG_MAIN]["ok"])
        p, calls = self.run_pass(s)
        self.assertNotIn("hub-release.sh --publish", calls, "a commit released is never released again, though the page still names the old one")

    def test_a_merge_that_touched_nothing_of_the_hub_releases_nothing(self):
        p, calls = self.run_pass(self.scripted(published=LONG_MAIN[:7], hub_published="abc1234", hub_changed="Apps/Topo/ChatView.swift\n"))
        self.assertNotIn("hub-release.sh --publish", calls)

    def test_a_failed_release_is_tried_again_once_and_then_only_said(self):
        s = self.scripted(published=LONG_MAIN[:7], hub_published="abc1234", hub_changed="Packages/TopoMind/x.swift\n", hub_exit=1)
        p, calls = self.run_pass(s)
        self.assertIn("hub-release.sh --publish", calls)
        text = Bridge.received[-1]["body"]["text"]
        self.assertIn("releasing the hub", text)
        self.assertIn("fake hub release", text)
        p, calls = self.run_pass(s)
        self.assertIn("hub-release.sh --publish", calls)
        self.assertIn("not tried again", Bridge.received[-1]["body"]["text"])
        p, calls = self.run_pass(s)
        self.assertNotIn("hub-release.sh --publish", calls)
        self.assertEqual(self.state_file()["hub_release"][LONG_MAIN]["tries"], janitor.HUB_TRIES)
        self.assertIn(f"is not released after {janitor.HUB_TRIES} tries", Bridge.received[-1]["body"]["text"],
                      "tries spent are said by the passes after, whatever the pass that spent them reported")

    def test_what_is_published_unread_releases_nothing(self):
        changed = "Packages/TopoMind/x.swift\n"
        for unread in ({"hub_down": True}, {"hub_page": "<html>"}, {"hub_page": "{}"}, {"hub_page": '{"commit": "main"}'},
                       {"hub_published": "abc1234", "hub_unknown": True}):
            p, calls = self.run_pass(self.scripted(published=LONG_MAIN[:7], hub_changed=changed, **unread))
            self.assertNotIn("hub-release.sh --publish", calls, unread)
            self.assertIn("could not check or release the hub", Bridge.received[-1]["body"]["text"], unread)
            self.assertEqual(self.state_file()["hub_release"], {}, unread)
            os.remove(self.state)

    def test_the_try_is_on_disk_before_the_release_runs(self):
        snap = os.path.join(self.work, "state-at-hub-release.json")
        s = self.scripted(published=LONG_MAIN[:7], hub_published="abc1234", hub_changed="project.yml\n", hub_snapshot=snap)
        self.run_pass(s)
        with open(snap) as f:
            at = json.load(f)["hub_release"][LONG_MAIN]
        self.assertEqual((at["ok"], at["tries"]), (None, 1), "a pass that dies under the release has counted its try")

    def test_a_release_past_its_bound_is_ended_with_what_it_started(self):
        late = os.path.join(self.work, "late")
        s = self.scripted(published=LONG_MAIN[:7], hub_published="abc1234", hub_changed="project.yml\n", hub_hang=late)
        began = time.time()
        p, calls = self.run_pass(s, extra=["--publish-timeout", "2"])
        self.assertLess(time.time() - began, 28, "the pass does not wait for what the release started")
        self.assertIs(self.state_file()["hub_release"][LONG_MAIN]["ok"], False)
        self.assertIn("process group was ended", Bridge.received[-1]["body"]["text"])
        time.sleep(max(0, 31 - (time.time() - began)))
        self.assertFalse(os.path.exists(late), "the release's own child was ended with it")

    def test_a_pass_ended_under_a_release_ends_the_release_with_it(self):
        late = os.path.join(self.work, "late")
        s = self.scripted(published=LONG_MAIN[:7], hub_published="abc1234", hub_changed="project.yml\n", hub_hang=late)
        began = time.time()
        p, calls = self.run_pass(s, kill_after=("hub release cwd=", signal.SIGTERM))
        self.assertLess(time.time() - began, 28)
        time.sleep(max(0, 31 - (time.time() - began)))
        self.assertFalse(os.path.exists(late), "the release and what it started ended with the pass")
        self.assertEqual(self.state_file()["hub_release"][LONG_MAIN]["tries"], 1, "and its try stays counted")

    def test_a_release_still_running_from_a_killed_pass_holds_the_next(self):
        late = os.path.join(self.work, "late")
        s = self.scripted(published=LONG_MAIN[:7], hub_published="abc1234", hub_changed="project.yml\n", hub_hang=late)
        self.run_pass(s, kill_after=("hub release cwd=", signal.SIGKILL))
        s2 = self.scripted(published=LONG_MAIN[:7], hub_published="abc1234", hub_changed="project.yml\n")
        p, calls = self.run_pass(s2)
        self.assertNotIn("hub-release.sh --publish", calls, "no second release beside the one still running")
        self.assertIn("still running", Bridge.received[-1]["body"]["text"])
        self.assertEqual(self.state_file()["hub_release"][LONG_MAIN]["tries"], 1, "and no try is counted for it")
        deadline = time.time() + 40
        while not os.path.exists(late) and time.time() < deadline:
            time.sleep(0.5)
        time.sleep(1)
        p, calls = self.run_pass(s2)
        self.assertIn("hub-release.sh --publish", calls, "once it has ended, the second try runs")

    def test_a_daemon_the_release_leaves_behind_holds_neither_the_pass_nor_the_next_try(self):
        s = self.scripted(published=LONG_MAIN[:7], hub_published="abc1234", hub_changed="project.yml\n", hub_exit=1, hub_daemon=True)
        began = time.time()
        p, calls = self.run_pass(s)
        self.assertLess(time.time() - began, 15, "the pass waits for the script, not for who holds its output")
        self.assertIn("fake hub release in", Bridge.received[-1]["body"]["text"], "what the release said is in the report")
        p, calls = self.run_pass(s)
        self.assertIn("hub-release.sh --publish", calls, "the daemon does not hold the lock: the second try runs")
        self.assertEqual(self.state_file()["hub_release"][LONG_MAIN]["tries"], 2)

    def test_a_release_record_outlives_the_week_while_main_stays(self):
        old = (datetime.now(timezone.utc) - timedelta(days=30)).isoformat()
        s = self.scripted(published=LONG_MAIN[:7], hub_published="abc1234", hub_changed="project.yml\n")
        with open(self.state, "w") as f:
            json.dump({"hub_release": {LONG_MAIN: {"at": old, "ok": True, "tries": 1}}}, f)
        for _ in range(2):
            p, calls = self.run_pass(s)
            self.assertNotIn("hub-release.sh --publish", calls)
        self.assertIn(LONG_MAIN, self.state_file()["hub_release"])
        with open(self.state, "w") as f:
            json.dump({"hub_release": {LONG_MAIN: {"at": old, "ok": False, "tries": janitor.HUB_TRIES}}}, f)
        for _ in range(2):
            p, calls = self.run_pass(s)
            self.assertNotIn("hub-release.sh --publish", calls, "the tries spent a month ago are still spent")

    def test_a_dry_run_releases_nothing(self):
        p, calls = self.run_pass(self.scripted(published=LONG_MAIN[:7], hub_published="abc1234", hub_changed="project.yml\n"), extra=["--dry-run"])
        self.assertNotIn("hub-release.sh --publish", calls)
        self.assertNotIn("worktree add", calls)

    def test_the_rerun_key_and_the_lines_are_on_disk_before_the_publish_runs(self):
        snap = os.path.join(self.work, "state-at-publish.json")
        s = self.scripted(published="abc1234", publish_snapshot=snap,
                          prs=[pr(), pr(number=8, headRefOid="feedface0")],
                          runs={HEAD: [run()], "feedface0": [run("failure", number=8)]},
                          jobs=jobs(test="success", codex="failure", reviewer_ran="failure"))
        p, calls = self.run_pass(s)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("publish-topo", calls)
        with open(snap) as f:
            at_publish = json.load(f)
        self.assertIn("8:feedface0", at_publish["rerun"])
        self.assertTrue(any("merged #7" in l for l in at_publish["pending"]))
        self.assertTrue(any("reran codex of #8" in l for l in at_publish["pending"]))
        self.assertIsNone(at_publish["publish"][LONG_MAIN]["ok"], "the publish is recorded as begun before it runs")
        self.assertTrue(self.state_file()["publish"][LONG_MAIN]["ok"])

    def test_a_pass_killed_under_the_publish_has_saved_and_does_nothing_twice(self):
        s = self.scripted(published="abc1234", publish_hang=30)
        with open(self.script, "w") as f:
            json.dump(s, f)
        proc = subprocess.Popen([sys.executable, SCRIPT, "--state", self.state, "--checkout", "/r/topo"],
                                env=self.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        self.assertIsNone(self.followed(proc, until=lambda calls: "publish-topo" in calls), "the publish never started")
        proc.send_signal(15)
        out, err = self.followed(proc)
        self.assertNotEqual(proc.returncode, -15, "SIGTERM was not turned into an ordinary exit")
        state = self.state_file()
        self.assertEqual((state["pending"], state["undelivered"]), ([], []), "the report was delivered before the process ended: " + err)
        self.assertTrue(any("merged #7" in l for l in Bridge.received[-1]["body"]["text"].splitlines()))
        self.assertIn("stopped early: SystemExit", Bridge.received[-1]["body"]["text"])
        self.assertIsNone(state["publish"][LONG_MAIN]["ok"])
        Bridge.received = []
        p, calls = self.run_pass(self.scripted(published="abc1234", prs=[], worktrees="worktree /r/topo\nHEAD 1111\nbranch refs/heads/main\n\n"))
        self.assertNotIn("publish-topo", calls, "a publish that was begun is not begun again inside the retry")
        self.assertEqual(Bridge.received, [])

    def test_a_publish_that_gives_no_answer_is_recorded_and_not_tried_every_pass(self):
        s = self.scripted(published="abc1234", publish_hang=3)
        p, calls = self.run_pass(s, extra=["--publish-timeout", "0.5"])
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("gave no answer", Bridge.received[-1]["body"]["text"])
        self.assertIsNone(self.state_file()["publish"][LONG_MAIN]["ok"])
        p, calls = self.run_pass(self.scripted(published="abc1234", prs=[], worktrees="worktree /r/topo\nHEAD 1111\nbranch refs/heads/main\n\n"))
        self.assertNotIn("publish-topo", calls)

    def test_an_install_page_that_cannot_be_read_is_said_and_never_republished(self):
        p, calls = self.run_pass(self.scripted(page_down=True))
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertNotIn("publish-topo", calls)
        self.assertIn("could not check or publish the install page", Bridge.received[-1]["body"]["text"])
        self.assertNotIn("publish", self.state_file()["publish"])

    def test_a_pass_that_stops_on_an_error_still_delivers_what_it_did_and_saves(self):
        # A PR the list answers with no head is a KeyError, which nothing inside the pass expects.
        p, calls = self.run_pass(self.scripted(prs=[pr(), {"number": 8, "isDraft": False}]))
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("gh pr merge 7", calls)
        text = Bridge.received[-1]["body"]["text"]
        self.assertIn("merged #7", text)
        self.assertIn("the pass stopped early: KeyError", text)
        self.assertEqual((self.state_file()["pending"], self.undelivered()), ([], []))

    def spent(self, **kw):
        """A PR whose reviewer never ran and whose one rerun is spent, with
        the failed codex job's log as `kw` gives it."""
        j = jobs(select="success", test="success", review_cap="success", codex=("failure", "Run Codex"),
                 post_feedback="skipped", reviewer_ran="failure", review_gate="failure")
        st = dict(self.seed, rerun={f"7:{HEAD}": {"run": 99, "job": "codex", "at": ago(timedelta(minutes=50))}})
        with open(self.state, "w") as f:
            json.dump(st, f)
        return self.scripted(runs={HEAD: [run("failure", since=timedelta(minutes=30))]}, jobs=j, **kw), j

    def limit_log(self, back):
        stamp = (datetime.now(timezone.utc) - timedelta(minutes=30)).strftime("%Y-%m-%dT%H:%M:%S.0000000Z")
        return (f"{stamp} ERROR: You've hit your usage limit. Upgrade to Pro (https://chatgpt.com/explore/pro), visit "
                f"https://chatgpt.com/settings/usage to purchase more credits or try again at {back:%I:%M %p}.\n")

    def age_allowance(self, by):
        st = self.state_file()
        st["allowance"][f"7:{HEAD}"] = (janitor.parse_time(st["allowance"][f"7:{HEAD}"]) - by).isoformat()
        with open(self.state, "w") as f:
            json.dump(st, f)

    def test_a_spent_reviewer_is_rerun_once_when_its_log_says_the_allowance_is_back(self):
        back = (datetime.now(timezone.utc) + timedelta(hours=2)).replace(second=0, microsecond=0)
        s, j = self.spent(codex_log=self.limit_log(back))
        p, calls = self.run_pass(s)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn(f"gh api --allow-escape-sequences repos/samdu/topo/actions/jobs/{job_id(j, 'codex')}/logs", calls)
        self.assertNotIn("run rerun", calls, "not before the time it gave")
        self.assertEqual(janitor.parse_time(self.state_file()["allowance"][f"7:{HEAD}"]), back)
        p, calls = self.run_pass(s)
        self.assertNotIn("/logs", calls, "read once per head")
        self.assertNotIn("run rerun", calls)
        self.age_allowance(timedelta(hours=2, minutes=1))
        p, calls = self.run_pass(s)
        self.assertIn(f"gh run rerun --repo samdu/topo --job {job_id(j, 'codex')}", calls)
        self.assertIn(f"7:allowance:{HEAD}", self.state_file()["rerun"])
        self.assertIn("the reviewer's allowance was back at", Bridge.received[-1]["body"]["text"])
        p, calls = self.run_pass(s)
        self.assertNotIn("run rerun", calls, "the allowance key persists: once per head")
        self.assertIn("The janitor reruns it no more", Bridge.received[-1]["body"]["text"], "both reruns spent: handed on")
        self.assertNotIn("/logs", calls)
        # A new head: the head's keys are pruned with it.
        self.run_pass(self.scripted(prs=[pr(headRefOid="f" * 40)], runs={}, jobs=j))
        st = self.state_file()
        self.assertFalse([k for k in list(st["rerun"]) + list(st["allowance"]) if k.endswith(HEAD)], "pruned with the head")

    def test_the_hand_on_is_said_though_nothing_the_red_line_was_said_of_has_changed(self):
        """Said red while the allowance rerun waited; the rerun made (a pass
        that reports nothing), red again with the same jobs and the same
        allowance time: the hand-on line is still said."""
        back = (datetime.now(timezone.utc) + timedelta(hours=2)).replace(second=0, microsecond=0)
        s, _ = self.spent(codex_log=self.limit_log(back))
        self.run_pass(s)
        self.assertIn("it is rerun once more after", Bridge.received[-1]["body"]["text"])
        before = len(Bridge.received)
        st = self.state_file()
        st["rerun"][f"7:allowance:{HEAD}"] = {"run": 99, "job": "codex", "at": ago(timedelta(minutes=20))}
        with open(self.state, "w") as f:
            json.dump(st, f)
        p, calls = self.run_pass(s)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertNotIn("run rerun", calls)
        self.assertGreater(len(Bridge.received), before, "a report went")
        self.assertIn("The janitor reruns it no more: hand it to an engineer", Bridge.received[-1]["body"]["text"])

    def test_a_log_with_no_time_waits_the_fixed_delay(self):
        s, j = self.spent(codex_log="::error::CODEX_AUTH_JSON secret is unset; the reviewer has no login.\n")
        p, calls = self.run_pass(s)
        self.assertEqual(p.returncode, 0, p.stderr)
        kept = janitor.parse_time(self.state_file()["allowance"][f"7:{HEAD}"]) - janitor.ALLOWANCE_WAIT
        self.assertLess(abs(kept - datetime.now(timezone.utc)), timedelta(minutes=2), "ALLOWANCE_WAIT after the pass")
        self.assertNotIn("run rerun", calls)
        self.age_allowance(janitor.ALLOWANCE_WAIT)
        p, calls = self.run_pass(s)
        self.assertIn(f"gh run rerun --repo samdu/topo --job {job_id(j, 'codex')}", calls)

    def test_the_log_is_read_only_for_a_spent_reviewer_and_a_failed_read_reruns_nothing(self):
        p, calls = self.run_pass(self.scripted(runs={HEAD: [run("failure")]}, jobs=jobs(test="success", codex="failure", reviewer_ran="failure")))
        self.assertNotIn("/logs", calls, "a first rerun reads no log")
        s, _ = self.spent(codex_log_error="HTTP 502")
        p, calls = self.run_pass(s)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("/logs", calls)
        self.assertNotIn("run rerun", calls)
        self.assertEqual(self.state_file().get("allowance"), {}, "nothing kept, so the next pass reads again")
        said = "".join(m["body"]["text"] for m in Bridge.received)
        self.assertIn("with its one rerun spent", said)
        self.assertNotIn("it is rerun once more after", said)
        self.assertNotIn("reruns it no more", said, "the allowance rerun may yet come")
        p, calls = self.run_pass(dict(s, codex_log_error=None, codex_log=self.limit_log(datetime.now(timezone.utc) + timedelta(hours=1))))
        self.assertIn("/logs", calls)
        self.assertIn(f"7:{HEAD}", self.state_file()["allowance"])
        self.assertIn("it is rerun once more after", Bridge.received[-1]["body"]["text"], "the time read is said, though the PR was said red before")

    def test_the_allowance_time_is_pruned_with_its_pr_and_head(self):
        s, j = self.spent(codex_log=self.limit_log(datetime.now(timezone.utc) + timedelta(hours=1)))
        self.run_pass(s)
        st = self.state_file()
        st["allowance"][f"9:{HEAD}"] = st["allowance"][f"7:{HEAD}"]   # another PR at the same head, since closed
        with open(self.state, "w") as f:
            json.dump(st, f)
        self.run_pass(s)
        self.assertEqual(list(self.state_file()["allowance"]), [f"7:{HEAD}"])

    def test_no_verdict_reruns_one_job_by_its_id_once_and_the_second_red_is_reported(self):
        j = jobs(select="success", test="success", review_cap="success", codex=("failure", "Run Codex"),
                 post_feedback="skipped", reviewer_ran="failure", review_gate="failure")
        s = self.scripted(runs={HEAD: [run("failure")]}, jobs=j)
        p, calls = self.run_pass(s)
        self.assertEqual(p.returncode, 0, p.stderr)
        reruns = [l for l in calls.splitlines() if l.startswith("gh run")]
        self.assertEqual(reruns, [f"gh run rerun --repo samdu/topo --job {job_id(j, 'codex')}"], "one job, never the run")
        self.assertNotIn("--failed", calls)
        self.assertNotIn("gh run rerun 99", calls)
        self.assertNotIn("pr merge", calls)
        done = self.state_file()["rerun"][f"7:{HEAD}"]
        self.assertEqual((done["run"], done["job"], set(done)), (99, "codex", {"run", "job", "at"}))
        self.assertIn("reran codex of #7 (buddy/x) (run 99) and the jobs that wait on it", Bridge.received[-1]["body"]["text"])
        p, calls = self.run_pass(s)
        self.assertNotIn("run rerun", calls)
        text = Bridge.received[-1]["body"]["text"]
        self.assertIn("with its one rerun spent", text)
        self.assertIn("(codex, reviewer_ran, review_gate)", text)

    def test_a_red_test_under_a_reviewer_that_never_ran_is_never_rerun(self):
        j = jobs(select="success", test="failure", reviewer_ran="failure", review_gate="failure")
        s = self.scripted(runs={HEAD: [run("failure")]}, jobs=j)
        for i in range(3):
            p, calls = self.run_pass(s)
            self.assertEqual(p.returncode, 0, p.stderr)
            self.assertNotIn("run rerun", calls, f"pass {i + 1}")
            self.assertEqual(self.state_file().get("rerun"), {}, f"pass {i + 1}")
        text = "".join(m["body"]["text"] for m in Bridge.received)
        self.assertEqual(text.count("nothing has moved"), 1, "said idle, once")
        self.assertNotIn("reran", text)

    def test_a_pr_list_that_cannot_be_read_keeps_the_rerun_state_and_the_pass_still_reports(self):
        j = jobs(test="success", codex="failure", reviewer_ran="failure")
        s = self.scripted(runs={HEAD: [run("failure")]}, jobs=j)
        p, calls = self.run_pass(s)
        self.assertEqual(calls.count("run rerun"), 1)
        self.assertIn(f"7:{HEAD}", self.state_file()["rerun"])
        p, calls = self.run_pass(dict(s, prs_garbage=True))
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn(f"7:{HEAD}", self.state_file()["rerun"], "an unread PR list is not an empty one")
        self.assertIn("could not read the open PRs", Bridge.received[-1]["body"]["text"])
        p, calls = self.run_pass(s)
        self.assertNotIn("run rerun", calls)

    def test_a_standing_condition_is_said_once_per_window(self):
        s = self.scripted(prs=[pr(body="- [ ] device: phone")])
        self.run_pass(s)
        p, calls = self.run_pass(s)
        self.assertEqual(sum("Proof box" in r["body"]["text"] for r in Bridge.received), 1)
        self.assertNotIn("pr merge", calls)

    def test_a_report_the_bridge_does_not_take_is_kept_and_one_it_refuses_for_good_is_dropped(self):
        Bridge.status = 503
        p, _ = self.run_pass(self.scripted())
        self.assertIn("kept for the next pass", p.stderr)
        self.assertTrue(any("merged #7" in l for l in self.undelivered()))
        self.assertEqual(self.state_file()["pending"], [], "the lines moved from pending to the undelivered message")
        Bridge.status = 200
        p, _ = self.run_pass(self.scripted(prs=[], worktrees="worktree /r/topo\nHEAD 1111\nbranch refs/heads/main\n\n"))
        self.assertTrue(any("merged #7" in l for l in Bridge.received[-1]["body"]["text"].splitlines()))
        self.assertEqual(self.undelivered(), [])
        Bridge.status = 400
        p, _ = self.run_pass(self.scripted())
        self.assertIn("dropped", p.stderr)
        self.assertEqual(self.undelivered(), [])

    def test_a_bridge_that_answers_badly_keeps_the_report_and_the_state(self):
        Bridge.short_body = True
        p, _ = self.run_pass(self.scripted())
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("kept for the next pass", p.stderr)
        self.assertIn("IncompleteRead", p.stderr)
        state = self.state_file()
        self.assertTrue(any("merged #7" in l for l in self.undelivered()))
        self.assertEqual(len(Bridge.received), 1, "the bridge took the message before answering badly")
        first = Bridge.received[0]["body"]
        self.assertEqual(state["undelivered"][0]["id"], first["id"])
        Bridge.short_body = False
        # The next pass has something new to say: it is a second message, and
        # the first is sent again exactly as it was, so a receiver keying on
        # the id sees the first once and the second as new.
        p, calls = self.run_pass(self.scripted(prs=[pr(body="- [ ] device: phone")],
                                               worktrees="worktree /r/topo\nHEAD 1111\nbranch refs/heads/main\n\n"))
        self.assertNotIn("pr merge", calls)
        self.assertEqual(len(Bridge.received), 3)
        self.assertEqual(Bridge.received[1]["body"], first, "the retry is the same message, id and text")
        self.assertIn("Proof box", Bridge.received[2]["body"]["text"])
        self.assertNotIn("merged #7", Bridge.received[2]["body"]["text"])
        self.assertNotEqual(Bridge.received[2]["body"]["id"], first["id"])
        self.assertEqual(self.undelivered(), [])

    def test_no_peer_token_keeps_the_report(self):
        os.remove(self.mesh_env)
        p, _ = self.run_pass(self.scripted())
        self.assertIn("no BRIDGE_PEER_TOKEN", p.stderr)
        self.assertTrue(self.undelivered())
        self.assertEqual(Bridge.received, [])

    def device_pass(self, **kw):
        s = self.scripted(prs=[boxed(isDraft=kw.pop("draft", False))], builds=[build(), {"number": 1, "title": "Mailbox: Buddy ↔ Topo", "body": build()["body"]}],
                          build_comments={"3": [result()]}, worktrees="worktree /r/topo\nHEAD 1111\nbranch refs/heads/main\n\n")
        s.update(kw)
        return s

    def test_a_silent_build_is_said_once_per_repeat(self):
        s = self.device_pass(builds=[dict(build(), createdAt=ago(timedelta(hours=30)))], build_comments={"3": []})
        p, calls = self.run_pass(s)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("--json number,title,body,createdAt", calls)
        said = lambda: "".join(m["body"]["text"] for m in Bridge.received).count("has had no device result")
        self.assertEqual(said(), 1)
        self.run_pass(s)
        self.assertEqual(said(), 1, "once per REPEAT")
        # Past REPEAT it is said again.
        st = self.state_file()
        key = f"7:build-silent:3:{HEAD}"
        self.assertIn(key, st["fired"])
        st["fired"][key] = (datetime.now(timezone.utc) - janitor.REPEAT - timedelta(minutes=1)).isoformat()
        with open(self.state, "w") as f:
            json.dump(st, f)
        self.run_pass(s)
        self.assertEqual(said(), 2, "again after REPEAT")

    def test_two_prs_on_one_silent_build_are_said_and_held_apart(self):
        other = "a second thing only a phone shows"
        two = dict(build(checks=(("log", 7, HEAD[:7], BOX), ("other", 8, HEAD[:7], other))), createdAt=ago(timedelta(hours=30)))
        prs = [boxed(), boxed(box=other, number=8, headRefName="buddy/y")]
        s = self.device_pass(prs=prs, builds=[two], build_comments={"3": []})
        self.run_pass(s)
        texts = "".join(m["body"]["text"] for m in Bridge.received)
        self.assertIn("#7 (buddy/x): samdu/topo-link#3", texts)
        self.assertIn("#8 (buddy/y): samdu/topo-link#3", texts)
        st = self.state_file()
        self.assertIn(f"7:build-silent:3:{HEAD}", st["fired"])
        self.assertIn(f"8:build-silent:3:{HEAD}", st["fired"])
        # #7's line comes due again and #8's does not: only #7 is said.
        st["fired"][f"7:build-silent:3:{HEAD}"] = (datetime.now(timezone.utc) - janitor.REPEAT - timedelta(minutes=1)).isoformat()
        with open(self.state, "w") as f:
            json.dump(st, f)
        Bridge.received = []
        self.run_pass(s)
        texts = "".join(m["body"]["text"] for m in Bridge.received)
        self.assertIn("#7 (buddy/x): samdu/topo-link#3", texts)
        self.assertNotIn("#8 (buddy/y): samdu/topo-link#3", texts)

    def written(self, verb):
        path = self.log + "." + verb
        if not os.path.exists(path):
            return []
        with open(path, newline="") as f:
            return f.read().split("\n=====\n")[:-1]

    def test_a_verified_device_box_is_ticked_in_the_body_read_just_before_and_cited(self):
        later = dict(boxed(), body=boxed()["body"] + "- [x] a line the engineer added since the list was read\r\n")
        p, calls = self.run_pass(self.device_pass(pr_now={"7": later}))
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(self.written("edit"), [later["body"].replace(f"- [ ] device: {BOX}", f"- [x] device: {BOX}")])
        self.assertEqual(len(self.written("comment")), 1)
        self.assertIn("issuecomment-10", self.written("comment")[0])
        self.assertLess(calls.index("userContentEdits"), calls.index("gh pr edit 7 --repo samdu/topo --body-file"))
        self.assertLess(calls.rindex("issue view 3 --repo samdu/topo-link", 0, calls.index("gh pr edit 7")), calls.rindex("userContentEdits", 0, calls.index("gh pr edit 7")),
                        "the description is the last thing read before it is written")
        self.assertGreater(calls.rindex("userContentEdits"), calls.index("gh pr edit 7"), "and it is read back after")
        self.assertLess(calls.index("gh pr edit 7"), calls.index("gh pr comment 7 --repo samdu/topo --body-file"))
        self.assertNotIn("issue view 1 ", calls, "an issue that is not a build's is not read")
        self.assertNotIn("pr merge", calls, "the tick merges nothing: another box stands")
        self.assertIn("ticked a device box of #7", Bridge.received[0]["body"]["text"])

    # The seven sequences below each change something as the janitor's edit
    # is on its way: after every read it decided over, before its write lands
    # (`meanwhile`, in the fake `gh`).

    TICKED = f"- [x] device: {BOX}"
    UNTICKED = f"- [ ] device: {BOX}"

    def told(self, words):
        return [r["body"]["text"] for r in Bridge.received if words in r["body"]["text"]]

    def test_a_head_that_moves_between_the_read_and_the_write_has_its_tick_undone(self):
        p, calls = self.run_pass(self.device_pass(meanwhile=[{"head": "fffffff0000"}]))
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(self.written("edit"), [boxed()["body"].replace(self.UNTICKED, self.TICKED), boxed()["body"]],
                         "ticked for the head it read, and unticked on reading the PR back at another")
        self.assertEqual(self.written("comment"), [], "no results are cited for a head the build did not carry")
        self.assertEqual(len(self.told("unticked again, since its head moved to fffffff")), 1)
        self.assertFalse(self.told("ticked a device box of"))

    def test_a_fail_posted_between_the_read_and_the_write_has_the_tick_undone(self):
        fail = result(status="fail", device="iPad", at=30)
        p, calls = self.run_pass(self.device_pass(meanwhile=[{"comment": {"3": fail}}]))
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(self.written("edit"), [boxed()["body"].replace(self.UNTICKED, self.TICKED), boxed()["body"]])
        self.assertEqual(self.written("comment"), [])
        self.assertEqual(len(self.told("unticked again, since a result that fails was posted")), 1)
        before = [result(), dict(fail)]
        p, calls = self.run_pass(self.device_pass(build_comments={"3": before}))
        self.assertNotIn("pr edit", calls, "and one posted before the read holds the box outright")

    def test_a_fail_posted_between_the_lists_read_and_the_read_before_the_write_holds_the_box(self):
        """The tick is decided over comments it reads itself, right before
        the write: the pass's own read, which had the pass alone, is not
        handed to it."""
        sh = Scripted(comments=[[result(), result(status="fail", device="iPad", at=30)]])
        self.assertEqual(janitor.tick_device_box(sh, boxed(), " " + BOX, HEAD), {"did": "left"})
        self.assertEqual(sh.wrote, [])

    def test_an_edit_made_between_the_read_and_the_write_leaves_the_box_unticked_and_is_said(self):
        """Finding 3. The janitor's write puts the engineer's edit back to
        what it was, and GitHub has no write that would not: so the count of
        the description's edits is read with it and read back, and when more
        than the janitor's own landed the box is unticked again, which holds
        the merge until a person has read the PR, and that is said."""
        mine = dict(boxed(), body=boxed()["body"] + "- [x] by eye: the engineer unticks this as the janitor writes\r\n")
        theirs = ["- [x] by eye", "- [ ] by eye"]
        ticked = mine["body"].replace(self.UNTICKED, self.TICKED)
        for i, earlier in enumerate((0, 1, 35)):   # never edited, edited once, and more edits than any page of the history
            p, calls = self.run_pass(self.device_pass(pr_now={"7": mine}, pr_edits={"7": earlier}, meanwhile=[{"replace": theirs}]))
            self.assertEqual(p.returncode, 0, p.stderr)
            self.assertEqual(self.written("edit")[2 * i:], [ticked, mine["body"]], f"{earlier} edits before: ticked, and unticked on reading the count back")
            self.assertEqual(self.written("comment"), [], "no results are cited for a tick that did not stand")
            self.assertEqual(len(self.told("somebody else edited the description between the read the tick was made from and the tick")), i + 1)
            self.assertNotIn("diff", calls, "nothing of the history but its count is asked for: an edit's `diff` is a summary, not a description")
        self.assertFalse(self.told("ticked a device box of"))
        # An edit made before the read is simply what the read shows: one write, cited.
        for earlier in (0, 1, 35):
            p, calls = self.run_pass(self.device_pass(pr_now={"7": mine}, pr_edits={"7": earlier}))
            self.assertEqual(self.written("edit")[-1], ticked)
        self.assertEqual((len(self.written("edit")), len(self.written("comment"))), (9, 3))

    def test_a_build_issue_closed_since_the_list_is_not_read_and_holds_its_checks(self):
        p, calls = self.run_pass(self.device_pass(builds_closed=["3"]))
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("issue view 3 --repo samdu/topo-link --json state,comments", calls)
        self.assertNotIn("pr edit", calls, "the list said open; the issue itself says closed")
        self.assertFalse(self.told("device"))
        p, calls = self.run_pass(self.device_pass(meanwhile=[{"close": ["3"]}]))
        self.assertEqual(self.written("edit"), [boxed()["body"].replace(self.UNTICKED, self.TICKED), boxed()["body"]],
                         "closed as the tick was on its way: unticked on reading the issue back")
        self.assertEqual(self.written("comment"), [])
        self.assertEqual(len(self.told("unticked again, since what verified it no longer did when the tick landed")), 1)
        sh = Scripted(comments=[None])
        self.assertEqual(janitor.tick_device_box(sh, boxed(), " " + BOX, HEAD), {"did": "left"}, "closed between the pass's read and the read before the write")
        self.assertEqual(sh.wrote, [])

    def test_a_tick_that_cannot_be_read_back_is_said_and_not_cited(self):
        p, calls = self.run_pass(self.device_pass(pr_now_error={"7": 1}))
        self.assertEqual(len(self.written("edit")), 1)
        self.assertEqual(self.written("comment"), [])
        self.assertEqual(len(self.told("so the tick is not confirmed; read its Proof by hand")), 1)
        # A history that does not show the write could hide an edit it overwrote: asked twice, then unticked.
        p, calls = self.run_pass(self.device_pass(history_lag=True))
        self.assertEqual(self.written("edit")[1:], [boxed()["body"].replace(self.UNTICKED, self.TICKED), boxed()["body"]])
        self.assertEqual(self.written("comment"), [])
        self.assertEqual(len(self.told("the description's edit history did not show the tick")), 1)
        # Somebody's edit beside the untick is said too: one write follows a tick, never a third.
        beside = [{"head": "fffffff0000"}, {"edit": 2, "replace": ["- [x] suite", "- [ ] suite"]}]
        p, calls = self.run_pass(self.device_pass(meanwhile=beside))
        self.assertEqual(len(self.written("edit")), 5)
        self.assertEqual(len(self.told("The untick was not the one edit since the read it was made from either")), 2, "said of the history that showed nothing, too")

    def test_a_tick_whose_write_fails_and_lands_all_the_same_is_read_back(self):
        """`gh` can time out, or exit non-zero, on a write GitHub applied. The
        failure is not taken for nothing written: the box is read back, and
        stands and is cited, or is unticked, as after any other write."""
        ticked = boxed()["body"].replace(self.UNTICKED, self.TICKED)
        p, calls = self.run_pass(self.device_pass(edit_exit=1, edit_lands=True, meanwhile=[{"head": "fffffff0000"}]))
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(self.written("edit"), [ticked, boxed()["body"]], "landed on a head that moved: found on the read back and unticked")
        self.assertEqual(self.written("comment"), [])
        self.assertEqual(len(self.told("unticked again, since its head moved to fffffff")), 1)
        self.assertFalse(self.told("could not be ticked"))
        sh = Scripted(comments=[[result()]], lands_refused=True)
        done = janitor.tick_device_box(sh, boxed(), " " + BOX, HEAD)
        self.assertEqual(done["did"], "ticked", "landed alone on the head it was decided at: it stands, for the caller to cite")
        self.assertEqual(sh.wrote, [("edit", ticked)])

    def test_a_pr_that_merges_as_its_box_is_ticked_is_cited_and_one_whose_head_moved_too_is_said(self):
        p, calls = self.run_pass(self.device_pass(meanwhile=[{"state": "MERGED"}]))
        self.assertEqual(len(self.written("edit")), 1)
        self.assertEqual(len(self.written("comment")), 1)
        p, calls = self.run_pass(self.device_pass(meanwhile=[{"state": "MERGED", "head": "fffffff0000"}]))
        self.assertEqual(len(self.written("edit")), 2, "nothing more is written to a PR that is no longer open")
        self.assertEqual(len(self.written("comment")), 1)
        self.assertEqual(len(self.told("it closed or merged while its device box was being ticked")), 1)

    def test_a_draft_is_ticked_too_and_a_dry_run_writes_nothing(self):
        p, calls = self.run_pass(self.device_pass(draft=True), extra=["--dry-run"])
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("dry-run: gh pr edit 7 --repo samdu/topo --body-file", p.stderr)
        self.assertEqual((self.written("edit"), self.written("comment")), ([], []))
        p, calls = self.run_pass(self.device_pass(draft=True))
        self.assertEqual(len(self.written("edit")), 1)

    def test_a_pr_that_moved_closed_or_lost_the_box_since_the_list_is_left(self):
        for now in (dict(boxed(), headRefOid="fffffff0000"), dict(boxed(), state="MERGED"), pr(body=f"- [x] device: {BOX}"), pr(body="rewritten")):
            p, calls = self.run_pass(self.device_pass(pr_now={"7": now}))
            self.assertEqual(p.returncode, 0, p.stderr)
            self.assertNotIn("pr edit", calls)
            self.assertNotIn("pr comment", calls)
        self.assertFalse(any("device" in r["body"]["text"] for r in Bridge.received), "and nothing is said of it")

    def test_no_pr_with_a_device_box_reads_nothing_of_the_mailbox(self):
        p, calls = self.run_pass(self.device_pass(prs=[pr(body="- [x] suite\n- [ ] by eye")]))
        self.assertNotIn("samdu/topo-link", calls)
        p, calls = self.run_pass(self.device_pass(builds=[build(checks=(("log", 8, HEAD[:7], BOX),))]))
        self.assertIn("issue list --repo samdu/topo-link", calls)
        self.assertNotIn("issue view", calls, "a build that names none of the open PRs has no comment read")

    def test_a_refused_tick_a_refused_comment_and_an_unreadable_mailbox_are_said(self):
        p, calls = self.run_pass(self.device_pass(edit_exit=1))
        self.assertIn("its device box could not be ticked", Bridge.received[-1]["body"]["text"])
        self.assertNotIn("pr comment", calls)
        self.assertNotIn("ticked a device box", Bridge.received[-1]["body"]["text"])
        self.assertEqual(calls.count("pr edit"), 1, "the box reads unticked after it: nothing to undo")
        p, calls = self.run_pass(self.device_pass(comment_exit=1))
        text = Bridge.received[-1]["body"]["text"]
        self.assertIn("ticked a device box of #7", text)
        self.assertIn("the comment citing its results was refused", text)
        n = len(Bridge.received)
        for _ in range(2):
            p, calls = self.run_pass(self.device_pass(builds_error="HTTP 502"))
            self.assertNotIn("pr edit", calls)
        self.assertEqual(len(Bridge.received), n + 1, "said once while it stands")
        self.assertIn("could not read the build issues of samdu/topo-link", Bridge.received[-1]["body"]["text"])

    def test_a_failed_check_and_a_moved_head_are_said_once(self):
        s = self.device_pass(build_comments={"3": [result(), result(status="fail", device="iPad", at=20)]})
        for _ in range(2):
            p, calls = self.run_pass(s)
            self.assertNotIn("pr edit", calls)
        said = [r["body"]["text"] for r in Bridge.received if "device check log failed" in r["body"]["text"]]
        self.assertEqual(len(said), 1)
        p, calls = self.run_pass(self.device_pass(builds=[build(checks=(("log", 7, "fffffff", BOX),))]))
        self.assertNotIn("pr edit", calls)
        self.assertIn("the head is now " + HEAD[:7], Bridge.received[-1]["body"]["text"])

    def test_the_count_is_read_again_from_the_body_read_just_before_the_write(self):
        for need in ("(2)", "(0)"):
            p, calls = self.run_pass(self.device_pass(pr_now={"7": boxed(need)}))
            self.assertEqual(p.returncode, 0, p.stderr)
            self.assertNotIn("pr edit", calls, "the box asks for " + need + " now, and one respondent passed")
        two = [result(), result(device="iPad", at=20)]
        p, calls = self.run_pass(self.device_pass(pr_now={"7": boxed("(2)")}, build_comments={"3": two}))
        self.assertEqual(self.written("edit"), [boxed("(2)")["body"].replace("[ ] device(2)", "[x] device(2)")])
        self.assertIn("the box asks for 2", self.written("comment")[0])

    def test_a_fail_on_one_build_holds_the_box_another_builds_results_pass(self):
        other = dict(build(), number=4, title="Build 404700 (21b2755)")
        for builds in ([build(), other], [other, build()]):
            p, calls = self.run_pass(self.device_pass(builds=builds, build_comments={"3": [result()], "4": [result(status="fail", at=20)]}))
            self.assertEqual(p.returncode, 0, p.stderr)
            self.assertNotIn("pr edit", calls)
        said = [r["body"]["text"] for r in Bridge.received if "device check log failed on samdu/topo-link#4" in r["body"]["text"]]
        self.assertEqual(len(said), 1)
        self.assertFalse(any("ticked a device box" in r["body"]["text"] for r in Bridge.received))

    def test_one_builds_results_that_cannot_be_read_are_said_once_hold_its_boxes_and_stop_no_other_build(self):
        elsewhere = build(number=4, title="Build 404700 (21b2755)", checks=(("other", 7, HEAD[:7], "another thing only a phone shows"),))
        s = self.device_pass(builds=[elsewhere, build()], build_comments_error={"4": "HTTP 502"})
        p, calls = self.run_pass(s)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(self.written("edit"), [boxed()["body"].replace(f"[ ] device: {BOX}", f"[x] device: {BOX}")],
                         "the build after it is still read, and the box it alone names is ticked")
        same = dict(build(), number=4, title="Build 404700 (21b2755)")
        s = self.device_pass(builds=[same, build()], build_comments_error={"4": "HTTP 502"})
        for _ in range(3):
            p, calls = self.run_pass(s)
            self.assertNotIn("pr edit", calls, "a box an unread issue names too is held: the results not read may hold a fail")
        said = [r["body"]["text"] for r in Bridge.received if "could not read the results on samdu/topo-link#4" in r["body"]["text"]]
        self.assertEqual(len(said), 1, "once while it stands")
        self.assertIn("build:4:read", self.state_file()["fired"])
        p, calls = self.run_pass(dict(s, builds=[build()], build_comments={}))
        self.assertNotIn("build:4:read", self.state_file()["fired"], "an issue no longer listed keeps no key")
        self.run_pass(s)
        p, calls = self.run_pass(self.device_pass(prs=[pr()]))
        self.assertFalse([k for k in self.state_file()["fired"] if k.startswith("build")], "and no PR with a device box keeps none")

    def test_a_mailbox_answer_of_the_wrong_shape_stops_the_step_and_not_the_pass_and_is_said_once(self):
        for builds, line in ((["x"], "build issues of samdu/topo-link"), ([{"title": "Build 1 (abc1234)", "body": build()["body"]}], "build issues of samdu/topo-link"),
                             ({"a": 1}, "build issues of samdu/topo-link"), (None, "results on samdu/topo-link#3")):
            n = len(Bridge.received)
            for _ in range(3):
                s = self.device_pass(builds=builds) if builds is not None else self.device_pass(build_comments={"3": [None, "x", {"body": 3}]})
                p, calls = self.run_pass(s)
                self.assertEqual(p.returncode, 0, p.stderr)
                self.assertNotIn("pr edit", calls)
                self.assertIn("gh api repos/samdu/topo/commits/main", calls, "the steps after it still run")
            texts = [r["body"]["text"] for r in Bridge.received[n:]]
            self.assertFalse(any("the pass stopped early" in t for t in texts))
            self.assertEqual(sum(line in t for t in texts), 1, f"{builds}: said once while it stands")
            with open(self.state, "w") as f:
                json.dump(self.seed, f)

    # The stuck cases (class Stuck's) through a whole pass.
    def texts(self, since=0):
        return "\n".join(r["body"]["text"] for r in Bridge.received[since:])

    def test_a_dev_build_behind_a_green_head_is_said_once_per_head(self):
        s = self.scripted(prs=[pr(isDraft=True)], runs={}, slots=[{"slot": "pr-7", "commit": "2ebe731"}],
                          gate={HEAD: 0}, worktrees="")
        p, calls = self.run_pass(s)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn(f"topo-suites-gate.sh /r/topo {HEAD}", calls)
        self.assertIn("topo-final-gate.sh 7", calls)
        self.assertIn(f"#7 (buddy/x): its dev build carries 2ebe731, but its head is {HEAD[:7]}, which is final", self.texts())
        n = len(Bridge.received)
        p, calls = self.run_pass(s)
        self.assertNotIn("dev build", self.texts(n))
        self.assertNotIn("topo-suites-gate", calls, "said at this head: not judged again")
        s["prs"] = [pr(isDraft=True, headRefOid="fedcba9876")]
        s["gate"] = {"fedcba9876": 0}
        self.run_pass(s)
        self.assertIn("its head is fedcba9", self.texts(n))

    def test_a_head_that_moved_from_its_build_in_tests_alone_keeps_its_build(self):
        s = self.scripted(prs=[pr(isDraft=True)], runs={}, slots=[{"slot": "pr-7", "commit": "2ebe731"}],
                          gate={HEAD: 0}, worktrees="", slot_diff=["Tests/Client/HarnessTests.swift", "Tests/ClientUI/ChatUITests.swift"])
        p, calls = self.run_pass(s)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn(f"git -C /r/topo diff -z --name-only --no-renames 2ebe731 {HEAD}", calls)
        self.assertNotIn("dev build", self.texts())
        self.assertIn("in Tests/ alone; the build stands", p.stdout + p.stderr)
        p, calls = self.run_pass(s)
        self.assertNotIn("diff -z", calls, "settled at this head: not judged again")
        # A path outside Tests/ beside them is a build behind.
        s["prs"], s["gate"] = [pr(isDraft=True, headRefOid="fedcba9876")], {"fedcba9876": 0}
        s["slot_diff"] = ["Tests/Client/HarnessTests.swift", "Apps/Client/ChatView.swift"]
        self.run_pass(s)
        self.assertIn("its dev build carries 2ebe731, but its head is fedcba9", self.texts())
        # So is a diff git could not make.
        s["prs"], s["gate"], s["slot_unknown"] = [pr(isDraft=True, headRefOid="0123456789")], {"0123456789": 0}, True
        self.run_pass(s)
        self.assertIn("its head is 0123456", self.texts())

    def test_a_path_that_only_looks_like_tests_is_said(self):
        s = self.scripted(prs=[pr(isDraft=True)], runs={}, slots=[{"slot": "pr-7", "commit": "2ebe731"}],
                          gate={HEAD: 0}, worktrees="", slot_diff=["\nTests/example.swift"])
        self.run_pass(s)
        self.assertIn(f"its dev build carries 2ebe731, but its head is {HEAD[:7]}", self.texts())

    def test_a_head_validated_on_github_and_never_here_is_said_once_per_head_on_drafts_too(self):
        old = [run_at(timedelta(hours=26, minutes=5), "failure", id=98), run_at(timedelta(hours=1), "failure")]
        s = self.scripted(prs=[pr(isDraft=True)], runs={HEAD: old}, jobs=jobs(test="failure"))
        said = lambda: sum("and no local/* status, so no suite has run on it" in m["body"]["text"] for m in Bridge.received)
        for _ in range(2):
            p, calls = self.run_pass(s)
            self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(said(), 1, "once a head, from the head's first run though a newer one stands")
        self.assertIn(f"#7 (buddy/x, a draft): its head {HEAD[:7]} has had a validate run for 26 h", Bridge.received[0]["body"]["text"])
        other = "fedcba9" + "1" * 33
        self.run_pass(dict(s, prs=[pr(isDraft=True, headRefOid=other)], runs={other: old}))
        self.assertEqual(said(), 2, "a new head is said again")
        os.remove(self.state)
        many = old + [run_at(timedelta(hours=1), "failure", id=200 + i) for i in range(98)]
        for kw in (dict(statuses={HEAD: ["local/topo_unit"]}), dict(jobs=jobs(test="success")),
                   dict(runs={HEAD: [run_at(timedelta(hours=2), "failure")]}),
                   dict(statuses={HEAD: ["ci/a"]}, statuses_total={HEAD: 101}), dict(runs={HEAD: many})):
            Bridge.received = []
            p, calls = self.run_pass(dict(s, **kw))
            self.assertEqual(p.returncode, 0, p.stderr)
            self.assertEqual(said(), 0, kw)
            if os.path.exists(self.state):
                os.remove(self.state)

    def test_a_final_green_pr_with_a_device_box_and_no_dev_build_is_said_once(self):
        s = self.scripted(prs=[pr(body="- [x] suite\n- [ ] device: the phone")], runs={HEAD: [run_at(timedelta(hours=3))]},
                          slots=[], gate={HEAD: 0}, final={"7": 0})
        said = lambda: sum("no dev build in its pr-7 slot" in m["body"]["text"] for m in Bridge.received)
        for _ in range(2):
            p, calls = self.run_pass(s)
            self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(said(), 1)
        self.assertIn("publish-topo.sh --dev 7", Bridge.received[0]["body"]["text"])
        other = "fedcba9" + "1" * 33
        self.run_pass(dict(s, prs=[pr(headRefOid=other, body="- [ ] device: the phone")], runs={other: [run_at(timedelta(hours=3))]},
                           gate={other: 0}))
        self.assertEqual(said(), 2, "a new head is said again")
        # A run red only at the review cap is final-at-cap when the gate says so: said too.
        os.remove(self.state)
        Bridge.received = []
        self.run_pass(dict(s, runs={HEAD: [run_at(timedelta(hours=3), "failure")]}))
        self.assertEqual(said(), 1, "final-at-cap")
        # Green a moment ago, a draft, or not final: nothing.
        os.makedirs(os.path.join(self.work, "github", "topo-ota-dev.pr", "pr-7.lock"))
        os.remove(self.state)
        Bridge.received = []
        self.run_pass(s)
        self.assertEqual(said(), 0, "a build being cut")
        os.rmdir(os.path.join(self.work, "github", "topo-ota-dev.pr", "pr-7.lock"))
        for kw in (dict(runs={HEAD: [run_at(timedelta(minutes=30))]}), dict(prs=[pr(isDraft=True, body="- [ ] device: the phone")]),
                   dict(final={"7": 1}), dict(slots=[{"slot": "pr-7", "commit": HEAD[:7]}]),
                   dict(prs=[pr(labels=[{"name": "held"}], body="- [ ] device: the phone")])):
            if os.path.exists(self.state):
                os.remove(self.state)
            Bridge.received = []
            p, calls = self.run_pass(dict(s, **kw))
            self.assertEqual(p.returncode, 0, p.stderr)
            self.assertEqual(said(), 0, kw)

    def test_a_pr_in_the_batch_build_has_a_build_and_one_that_moved_past_it_is_said(self):
        batch = {"slot": "integration", "commit": "abcdef0", "prs": [{"pr": 7, "head": HEAD}]}
        s = self.scripted(prs=[pr(body="- [x] suite\n- [ ] device: the phone")], runs={HEAD: [run_at(timedelta(hours=3))]},
                          slots=[batch], gate={HEAD: 0}, final={"7": 0})
        p, calls = self.run_pass(s)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertNotIn("no dev build", self.texts(), "the batch build carries it")
        self.assertNotIn("batch build", self.texts(), "at its head")
        other = "fedcba9" + "1" * 33
        moved = dict(s, prs=[pr(headRefOid=other, body="- [ ] device: the phone")], runs={other: [run_at(timedelta(hours=3))]},
                     gate={other: 0}, slot_diff=["Apps/Client/ChatView.swift"])
        lock = os.path.join(self.work, "github", "topo-ota-dev.pr", "integration.lock")
        os.makedirs(lock)
        self.run_pass(moved)
        self.assertNotIn("batch build", self.texts(), "a batch being cut")
        os.rmdir(lock)
        self.run_pass(moved)
        self.assertIn(f"#7 (buddy/x): the batch build in the integration slot carries it at {HEAD[:7]}, but its head is fedcba9", self.texts())
        self.assertNotIn("no dev build", self.texts())
        n = len(Bridge.received)
        self.run_pass(moved)
        self.assertNotIn("batch build", self.texts(n), "once a head")

    def test_a_slot_whose_pr_has_merged_is_said_once_and_forgotten_with_the_slot(self):
        s = self.scripted(prs=[pr(isDraft=True)], runs={}, slots=[{"slot": "pr-858", "commit": "2653d87"}],
                          pr_states={"858": "MERGED"}, pr_closed={"858": lately(timedelta(hours=3, minutes=1))})
        said = lambda: sum("the dev slot pr-858 (2653d87) still stands" in m["body"]["text"] for m in Bridge.received)
        for _ in range(2):
            p, calls = self.run_pass(s)
            self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(said(), 1)
        self.assertIn("#858 merged 3 h ago", Bridge.received[0]["body"]["text"])
        self.assertIn("devslot:858:2653d87", self.state_file()["fired"])
        p, calls = self.run_pass(dict(s, slots=[]))
        self.assertNotIn("devslot:858:2653d87", self.state_file()["fired"], "the slot gone, its line is forgotten")
        Bridge.received = []
        p, calls = self.run_pass(dict(s, pr_closed={"858": lately(timedelta(minutes=20))}))
        self.assertEqual(said(), 0, "inside SLOT_WAIT of the merge")

    def test_a_suite_past_its_usual_time_is_said_once_with_the_kill(self):
        slot = os.path.join(self.work, "Library", "Caches", "topo-validate", "slots", "1")
        os.makedirs(slot)
        began = (datetime.now(timezone.utc) - timedelta(minutes=100)).strftime("%a %b %d %H:%M:%S %Y")
        with open(os.path.join(slot, "suite"), "w") as f:
            f.write(f"5151\n{began}\nscripts\n")
        said = lambda: [m["body"]["text"] for m in Bridge.received if "suite scripts, pid 5151" in m["body"]["text"]]
        for _ in range(2):
            p, calls = self.run_pass(self.scripted(lstart={"5151": began}))
            self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(len(said()), 1)
        self.assertIn("has run 100 min, past the 40 min it is given (it usually takes about 10 min)", said()[0])
        self.assertIn("`kill 5151` on buddybox", said()[0])
        p, _ = self.run_pass(self.scripted())   # its pid gone: nothing stands, and its key goes
        self.assertFalse([k for k in self.state_file()["fired"] if k.startswith("suite:")])
        # Inside what it is given: nothing.
        began = (datetime.now(timezone.utc) - timedelta(minutes=35)).strftime("%a %b %d %H:%M:%S %Y")
        with open(os.path.join(slot, "suite"), "w") as f:
            f.write(f"5151\n{began}\nscripts\n")
        Bridge.received = []
        self.run_pass(self.scripted(lstart={"5151": began}))
        self.assertEqual(said(), [])

    def test_an_outage_past_the_cap_drains_as_one_summed_drop_notice(self):
        with open(self.state, "w") as f:
            json.dump(self.seed, f)
        Bridge.status = 503
        for i in range(4):
            # Each pass names PRs of its own, so no two lines fold.
            prs = [pr(number=1000 + 100 * i + j, headRefOid=f"{i}{j:039d}") for j in range(70)]
            p, _ = self.run_pass(self.scripted(prs=prs, worktrees="worktree /r/topo\nHEAD 1111\nbranch refs/heads/main\n\n"))
            self.assertEqual(p.returncode, 0, p.stderr)
            if i == 0:
                self.assertEqual(len(self.state_file()["undelivered"][0]["lines"]), 70, "a pass says its 70 lines and nothing else")
        # The fourth pass's digest ran past the cap: it took the first pass's posted message
        # whole, then lost its own oldest lines, and has been posted in its turn.
        self.assertEqual(len(self.state_file()["undelivered"]), 1)
        Bridge.status = 200
        Bridge.received = []
        self.run_pass(self.scripted(prs=[], worktrees="worktree /r/topo\nHEAD 1111\nbranch refs/heads/main\n\n"))
        texts = [m["body"]["text"] for m in Bridge.received]
        self.assertEqual(len(texts), 1, texts and texts[-1][:300])
        notices = [l for t in texts for l in t.splitlines() if "not delivered in time" in l]
        self.assertEqual(len(notices), 1, notices)
        last = texts[0].splitlines()
        self.assertEqual(len(last) - 1, janitor.PENDING_MAX)
        dropped = int(re.match(r"- (\d+) older lines", last[-1]).group(1))
        self.assertEqual(dropped, 4 * 70 - (janitor.PENDING_MAX - 1), "every line that went is counted once")
        self.assertIn("#1369 (", texts[0], "the newest lines are kept")
        self.assertNotIn("#1100 (", texts[0], "the oldest folded lines went")
        self.assertNotIn("#1000 (", texts[0], "and the first pass's posted message")
        self.assertEqual(self.undelivered(), [])

    def test_main_the_checkout_lacks_is_fetched_before_the_hubs_paths_are_compared(self):
        s = self.scripted(published=LONG_MAIN[:7], hub_published="abc1234", hub_changed="Apps/TopoHub/HubModel.swift\n",
                          missing=[LONG_MAIN], fetch_brings=["main"])
        p, calls = self.run_pass(s)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("git -C /r/topo fetch --quiet origin main", calls)
        self.assertLess(calls.index("fetch --quiet origin main"), calls.index(f"diff -z --name-only --no-renames abc1234 {LONG_MAIN}"))
        self.assertIn("hub-release.sh --publish", calls)
        # A fetch that does not bring main leaves the compare failing: said, and nothing released.
        os.remove(self.state)
        p, calls = self.run_pass(dict(s, fetch_brings=[]))
        self.assertNotIn("hub-release.sh --publish", calls)
        self.assertIn("could not check or release the hub", Bridge.received[-1]["body"]["text"])

    def test_a_commit_the_checkout_lacks_is_fetched_with_the_head_before_the_compare(self):
        for gone in ("2ebe731", HEAD):
            Bridge.received = []
            open(self.log, "w").close()
            with open(self.state, "w") as f:
                json.dump(self.seed, f)
            s = self.scripted(prs=[pr(isDraft=True)], runs={}, slots=[{"slot": "pr-7", "commit": "2ebe731"}], gate={HEAD: 0},
                              worktrees="", slot_diff=["Tests/Client/HarnessTests.swift"], missing=[gone], fetch_brings=[HEAD])
            p, calls = self.run_pass(s)
            self.assertEqual(p.returncode, 0, p.stderr)
            self.assertIn(f"git -C /r/topo fetch --quiet origin {HEAD}", calls, gone)
            self.assertLess(calls.index(f"fetch --quiet origin {HEAD}"), calls.index("diff -z"), gone)
            self.assertNotIn("dev build", self.texts(), f"{gone}: compared after the fetch, Tests/ alone")
        # A fetch that brings the wrong thing leaves the compare failing, and the line is said.
        Bridge.received = []
        with open(self.state, "w") as f:
            json.dump(self.seed, f)
        s.update(missing=["2ebe731"], fetch_brings=["something-else"])
        self.run_pass(s)
        self.assertIn("its dev build carries 2ebe731", self.texts())

    def test_a_compare_keeps_every_byte_of_a_path(self):
        repo = os.path.join(self.work, "bytes-repo")
        git = lambda *a, **kw: subprocess.run(["git", "-C", repo, *a], check=True, capture_output=True, **kw).stdout.strip()
        subprocess.run(["git", "init", "-q", repo], check=True)
        env = dict(os.environ, GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@t", GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@t")
        blob = git("hash-object", "-w", "--stdin", input=b"x").decode()
        names = [b"Tests/a\r", b"Tests/b\r\nc", b"Apps/\xff.swift", b"\nTests/d.swift"]
        commits = []
        for paths in ([b"keep"], [b"keep", *names]):
            subprocess.run(["git", "-C", repo, "read-tree", "--empty"], check=True)
            for n in paths:
                subprocess.run([b"git", b"-C", os.fsencode(repo), b"update-index", b"--add", b"--cacheinfo", b"100644," + blob.encode() + b"," + n], check=True)
            tree = git("write-tree").decode()
            commits.append(git("commit-tree", tree, *(["-p", commits[-1]] if commits else []), "-m", "x", env=env).decode())
        got = janitor.Shell().paths_between(repo, *commits)
        self.assertEqual(sorted(os.fsencode(p) for p in got), sorted(names))
        self.assertFalse(janitor.tests_only(got))
        self.assertTrue(janitor.tests_only([p for p in got if p.startswith("Tests/")]))

    def test_tests_only_is_every_path_under_tests(self):
        self.assertTrue(janitor.tests_only(["Tests/Client/A.swift", "Tests/Fixtures/x.wav"]))
        self.assertTrue(janitor.tests_only([]), "the same tree")
        self.assertFalse(janitor.tests_only(["Tests/Client/A.swift", "Apps/Client/A.swift"]))
        self.assertFalse(janitor.tests_only(["scripts/tests/janitor_test.py"]))
        self.assertFalse(janitor.tests_only(["Packages/TopoCore/Tests/X.swift"]))

    def test_a_behind_build_whose_head_has_not_passed_or_is_being_cut_says_nothing(self):
        s = self.scripted(prs=[pr(isDraft=True)], runs={}, slots=[{"slot": "pr-7", "commit": "2ebe731"}],
                          gate={HEAD: 1}, worktrees="")
        self.run_pass(s)
        self.assertNotIn("dev build", self.texts())
        os.makedirs(os.path.join(self.work, "github", "topo-ota-dev.pr", "pr-7.lock"))
        s["gate"] = {HEAD: 0}
        p, calls = self.run_pass(s)
        self.assertNotIn("topo-suites-gate", calls)
        self.assertNotIn("dev build", self.texts())

    def test_a_behind_build_on_a_pr_in_review_says_nothing_and_is_judged_again(self):
        s = self.scripted(prs=[pr(isDraft=True)], runs={}, slots=[{"slot": "pr-7", "commit": "2ebe731"}],
                          gate={HEAD: 0}, final={"7": 1}, worktrees="")
        p, calls = self.run_pass(s)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("topo-final-gate.sh 7", calls)
        self.assertNotIn("topo-suites-gate", calls, "not final: the suites are not asked")
        self.assertNotIn("dev build", self.texts())
        s["final"] = {"7": 0}
        self.run_pass(s)
        self.assertIn("which is final and has passed its suites", self.texts(), "final now: said")

    def test_a_final_gate_that_cannot_judge_is_said_once_while_it_stands_and_again_when_it_comes_back(self):
        s = self.scripted(prs=[pr(isDraft=True)], runs={}, slots=[{"slot": "pr-7", "commit": "2ebe731"}],
                          gate={HEAD: 0}, final={"7": 2}, worktrees="")
        self.run_pass(s)
        self.run_pass(s)
        self.assertEqual(self.texts().count("the final gate could not judge #7"), 1, "said once while it stands")
        s["final"] = {"7": 1}
        self.run_pass(s)
        self.assertEqual(self.texts().count("the final gate could not judge #7"), 1, "a judgement clears it")
        s["final"] = {"7": 2}
        self.run_pass(s)
        self.assertEqual(self.texts().count("the final gate could not judge #7"), 2, "said again when it comes back")

    def test_a_gate_that_cannot_judge_or_slots_that_do_not_answer_are_said_once(self):
        s = self.scripted(prs=[pr(isDraft=True)], runs={}, slots=[{"slot": "pr-7", "commit": "2ebe731"}],
                          gate={HEAD: 2}, worktrees="")
        self.run_pass(s)
        self.run_pass(s)
        self.assertEqual(self.texts().count("the suites gate could not judge"), 1)
        s = dict(s, slots_down=True)
        self.run_pass(s)
        self.run_pass(s)
        self.assertEqual(self.texts().count("could not read the dev slots"), 1)

    def test_a_pane_in_the_branchs_worktree_owns_its_pr_whatever_its_session_is_called(self):
        wt = "worktree /r/topo\nHEAD 1111\nbranch refs/heads/main\n\nworktree /w/topo-gone\nHEAD 2222\nbranch refs/heads/buddy/gone\n\n"
        s = self.scripted(prs=[pr(mergeStateStatus="DIRTY", headRefName="buddy/gone")], runs={}, worktrees=wt,
                          panes="topo-other-name\t/w/topo-gone/Packages")
        self.run_pass(s)
        self.assertNotIn("stands to merge main in", self.texts())
        s["panes"] = "topo-other-name\t/w/topo-gone-2"
        self.run_pass(s)
        self.assertEqual(self.texts().count("stands to merge main in"), 1, "a sibling path is not the worktree")

    def test_working_is_the_branches_a_pane_stands_in(self):
        wts = [{"path": "/w/a", "branch": "buddy/a"}, {"path": "/w/b", "branch": "buddy/b"}, {"path": "/w/c"}]
        self.assertEqual(janitor.working([("s", "/w/a"), ("t", "/w/b/x/y"), ("u", "/w/c")], wts),
                         {"buddy/a", "buddy/b"})
        self.assertEqual(janitor.working([("v", "/w/ab")], wts), set(), "a sibling path is not the worktree")

    def test_a_pane_owns_only_its_worktrees_branch_and_no_session_name(self):
        # A pane in buddy/a's worktree is buddy/a's, not a session called a or topo-a,
        # so a PR on buddy/topo-a with neither its session nor its worktree occupied is abandoned.
        wt = "worktree /r/topo\nHEAD 1111\nbranch refs/heads/main\n\nworktree /w/topo-a\nHEAD 2222\nbranch refs/heads/buddy/a\n\n"
        s = self.scripted(prs=[pr(mergeStateStatus="DIRTY", headRefName="buddy/topo-a")], runs={}, worktrees=wt,
                          panes="unrelated\t/w/topo-a")
        self.run_pass(s)
        self.assertEqual(self.texts().count("stands to merge main in"), 1, self.texts())

    def test_worktrees_unread_leave_the_session_names_to_judge(self):
        prs = [pr(mergeStateStatus="DIRTY", headRefName="buddy/gone")]
        s = self.scripted(prs=prs, runs={}, worktrees="", worktrees_fail=True, panes="topo-gone\t/anywhere")
        self.run_pass(s)
        self.assertNotIn("stands to merge main in", self.texts(), "its named session stands")
        s["panes"] = "topo-other\t/anywhere"
        self.run_pass(s)
        self.assertEqual(self.texts().count("stands to merge main in"), 1, "an unrelated session is not its engineer")

    def test_working_compares_real_paths(self):
        # tmux reports a process's real path, git the path the worktree was added at.
        with tempfile.TemporaryDirectory() as d:
            real = os.path.join(d, "real")
            os.makedirs(os.path.join(real, "wt", "sub"))
            os.symlink(real, os.path.join(d, "link"))
            wts = [{"path": os.path.join(d, "link", "wt"), "branch": "buddy/a"}]
            self.assertEqual(janitor.working([("s", os.path.join(real, "wt", "sub"))], wts), {"buddy/a"})
            self.assertEqual(janitor.working([("s", os.path.join(d, "link", "wt"))],
                                             [{"path": os.path.join(real, "wt"), "branch": "buddy/a"}]), {"buddy/a"})

    def test_a_conflicted_pr_with_no_session_is_said_once_per_head(self):
        s = self.scripted(prs=[pr(mergeStateStatus="DIRTY", headRefName="buddy/gone")], runs={}, worktrees="",
                          panes="topo-other\t/x")
        self.run_pass(s)
        self.run_pass(s)
        self.assertEqual(self.texts().count("stands to merge main in"), 1)
        s["panes"] = "topo-gone\t/x"
        s["prs"] = [pr(mergeStateStatus="DIRTY", headRefName="buddy/gone", headRefOid="fedcba9876")]
        self.run_pass(s)
        self.assertEqual(self.texts().count("stands to merge main in"), 1, "its session stands")

    def test_a_reviewer_cancelled_run_has_codex_rerun(self):
        j = jobs(select="success", test="success", review_cap="success", codex="cancelled", post_feedback="success",
                 reviewer_ran="failure", review_gate="failure")
        s = self.scripted(runs={HEAD: [run("cancelled")]}, jobs=j, worktrees="")
        p, calls = self.run_pass(s)
        self.assertIn(f"gh run rerun --repo samdu/topo --job {job_id(j, 'codex')}", calls)
        self.assertNotIn("--failed", calls)
        self.assertIn("reran codex of #7", self.texts())

    def test_a_run_cancelled_whole_is_rerun_whole_once_per_head(self):
        j = jobs(select="cancelled", test="cancelled", review_cap="cancelled", codex="cancelled",
                 post_feedback="cancelled", reviewer_ran="cancelled", review_gate="cancelled")
        s = self.scripted(runs={HEAD: [run("cancelled")]}, jobs=j, worktrees="")
        p, calls = self.run_pass(s)
        self.assertEqual(p.returncode, 0, p.stderr)
        reruns = [l for l in calls.splitlines() if l.startswith("gh run")]
        self.assertEqual(reruns, ["gh run rerun --repo samdu/topo 99"], "the run, never a job")
        self.assertEqual(self.state_file()["rerun"][f"7:run:{HEAD}"]["run"], 99)
        self.assertIn("reran #7 (buddy/x)'s validate run 99 whole", self.texts())
        p, calls = self.run_pass(s)
        self.assertNotIn("run rerun", calls, "once per head")
        self.assertIn("its one rerun is spent", self.texts())

    def test_a_rerun_is_spent_before_it_is_asked_for_so_a_refusal_is_not_a_second_chance(self):
        # GitHub may take a rerun and the pass end before it hears back: the
        # record is written first, and a failed ask is as spent as an answered one.
        for j_ in ([], jobs(select="success", test="success", review_cap="success", codex="cancelled",
                            post_feedback="skipped", reviewer_ran="failure", review_gate="failure")):
            self.setUp()
            s = self.scripted(runs={HEAD: [run("cancelled")]}, jobs=j_, worktrees="", rerun_refused="HTTP 502",
                              state_at_rerun=self.state)
            p, calls = self.run_pass(s)
            self.assertEqual(p.returncode, 0, p.stderr)
            self.assertIn("gh run rerun", calls)
            with open(self.state + ".at-rerun") as f:
                at_ask = json.load(f).get("rerun", {})
            self.assertEqual(len([k for k in at_ask if k.endswith(HEAD)]), 1, "saved before the ask")
            self.assertEqual(len([k for k in self.state_file()["rerun"] if k.endswith(HEAD)]), 1)
            self.assertIn("rerun refused, and not asked again at this head: ", self.texts())
            p, calls = self.run_pass(s)
            self.assertNotIn("run rerun", calls)

    def test_a_queued_run_beside_a_cancelled_one_is_waited_on(self):
        at = run("cancelled")["created_at"]
        live = dict(run(status="queued", conclusion=None), id=98, created_at=at)
        s = self.scripted(runs={HEAD: [run("cancelled"), live]}, worktrees="")
        p, calls = self.run_pass(s)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertNotIn("run rerun", calls)
        self.assertNotIn("/runs/99/jobs", calls)

    def test_a_pass_merges_nothing_that_changes_its_own_validation_or_whose_files_it_cannot_read(self):
        f = lambda name, was=None: {"filename": name, "previous_filename": was}
        p, calls = self.run_pass(self.scripted(worktrees="", files={HEAD: [f("Apps/x.swift"), f("scripts/review-prompt.sh")]}))
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn(f"compare/main...{HEAD}", calls)
        self.assertNotIn("pr merge", calls)
        self.assertIn("so its own copy validated it", self.texts())
        # A rename out of a protected path is caught by the path it had.
        p, calls = self.run_pass(self.scripted(worktrees="", files={HEAD: [f("scripts/ordinary.sh", "scripts/review-prompt.sh")]}))
        self.assertNotIn("pr merge", calls)
        self.assertIn("scripts/review-prompt.sh", self.texts())
        # A compare at its 300-file limit is not read as whole.
        p, calls = self.run_pass(self.scripted(worktrees="", files={HEAD: [f(f"Apps/f{i}.swift") for i in range(300)]}))
        self.assertNotIn("pr merge", calls)
        p, calls = self.run_pass(self.scripted(worktrees="", files={HEAD: [f(f"Apps/f{i}.swift") for i in range(299)]}))
        self.assertIn("pr merge 7", calls)
        p, calls = self.run_pass(self.scripted(worktrees="", files_error="HTTP 502"))
        self.assertNotIn("pr merge", calls)
        self.assertIn("could not be read whole", self.texts())

    def test_a_merge_github_refuses_is_said_with_the_refusal(self):
        s = self.scripted(worktrees="", merge_refused="Pull request is not mergeable: the merge commit cannot be cleanly created")
        self.run_pass(s)
        self.assertIn("#7: merge refused", self.texts())
        self.assertIn("cannot be cleanly created", self.texts())


    # Ticked device boxes over PRs that are not merging (class TickedFirst's) through a whole pass.
    def report_lines(self, since=0):
        return [l for r in Bridge.received[since:] for l in r["body"]["text"].split("\n")[1:]]

    def test_a_ticked_pr_held_by_a_blocking_verdict_leads_the_report(self):
        red = jobs(select="success", test="success", review_cap="success", codex="success", post_feedback="success",
                   reviewer_ran="success", review_gate="failure")
        other = pr(number=6, headRefOid="0ther00", updatedAt=ago(timedelta(hours=2)))
        ticked = pr(body="- [x] suite\n- [x] device: the phone shows it")
        s = self.scripted(prs=[other, ticked], runs={"0ther00": [run("failure", number=6)], HEAD: [run("failure")]},
                          jobs=red, worktrees="")
        p, _ = self.run_pass(s)
        self.assertEqual(p.returncode, 0, p.stderr)
        got = self.report_lines()
        self.assertTrue(got[0].startswith("- first, Sam's device test is ticked and it is not merging: #7"), got)
        self.assertTrue(any(l.startswith("- #6") for l in got[1:]), got)
        n = len(Bridge.received)
        self.run_pass(s)
        self.assertFalse(any("#7" in l for l in self.report_lines(n)), "said once while it stands")

    def test_a_ticked_pr_waiting_only_on_another_box_does_not_lead(self):
        s = self.scripted(prs=[pr(body="- [x] device: the phone shows it\n- [ ] the docs say so")], worktrees="")
        self.run_pass(s)
        self.assertFalse(any("first," in l for l in self.report_lines()))

    def test_a_ticked_pr_whose_merge_is_refused_leads_with_the_refusal(self):
        s = self.scripted(prs=[pr(body="- [x] suite\n- [x] device: the phone shows it")], worktrees="",
                          merge_refused="the merge commit cannot be cleanly created")
        self.run_pass(s)
        got = self.report_lines()
        self.assertTrue(got[0].startswith("- first, Sam's device test is ticked and it is not merging: #7: merge refused"), got)

    def test_a_ticked_draft_is_said_once_a_day_whatever_moves_and_does_not_lead(self):
        body = "- [x] device: the phone shows it"
        draft = lambda head=HEAD, runs=None, **kw: self.scripted(prs=[pr(isDraft=True, headRefOid=head, **dict({"body": body}, **kw))],
                                                                 runs=runs or {}, worktrees="")
        said = lambda: sum("is a draft at" in l for l in self.report_lines())
        self.run_pass(draft())
        self.assertEqual(said(), 1)
        self.assertFalse(any(l.startswith("- first,") for l in self.report_lines()), self.report_lines())
        # The same pass again, a commit, a check, a label, a box: still that draft.
        for s in (draft(), draft("fff0000"), draft("fff0000", runs={"fff0000": [run("failure")]}),
                  draft("fff0000", labels=[{"name": "held"}]), draft("fff0000", body=body + "\n- [ ] suite")):
            self.run_pass(s)
        self.assertEqual(said(), 1, self.report_lines())
        self.assertIn("draft:7", self.state_file()["fired"])
        self.backdate(hours=25)
        self.run_pass(draft("fff0000"))
        self.assertEqual(sum("is a draft at fff0000" in l for l in self.report_lines()), 1, "once more a day on, at its head now")
        self.assertEqual(self.digests(), [], "a line said daily is not named by the digest too")
        self.run_pass(self.scripted(prs=[], worktrees=""))
        self.assertNotIn("draft:7", self.state_file()["fired"], "a PR no longer open is forgotten")

    def test_a_ticked_draft_that_comes_to_conflict_is_said_again(self):
        body = "- [x] device: the phone shows it"
        self.run_pass(self.scripted(prs=[pr(isDraft=True, body=body)], runs={}, worktrees=""))
        n = len(Bridge.received)
        self.run_pass(self.scripted(prs=[pr(isDraft=True, body=body, mergeStateStatus="DIRTY")], runs={}, worktrees=""))
        got = self.report_lines(n)
        self.assertTrue(any("conflicts with main" in l for l in got), got)
        self.assertFalse(any(l.startswith("- first,") for l in got), got)

    def test_ticked_drafts_on_a_first_run_are_one_digest_line(self):
        os.remove(self.state)
        body = "- [x] device: the phone shows it"
        drafts = [pr(number=k, isDraft=True, headRefOid=f"{k}" * 7, body=body) for k in (5, 6, 7, 8)]
        self.run_pass(self.scripted(prs=drafts, runs={}, worktrees=""))
        got = self.report_lines()
        self.assertFalse(any(l.startswith("- first, Sam's") for l in got), got)
        self.assertEqual(sum("first pass with no record" in l for l in got), 1, got)
        self.assertIn("#5 (draft), #6 (draft), #7 (draft), #8 (draft)", "\n".join(got))
        self.run_pass(self.scripted(prs=drafts, runs={}, worktrees=""))
        self.assertEqual(self.report_lines(), got, "and the pass after it is quiet")

    def test_a_ticked_draft_is_in_one_first_digest_while_the_pr_list_is_not_read_whole(self):
        os.remove(self.state)
        s = self.scripted(prs=[pr(isDraft=True, body="- [x] device: the phone shows it"), pr(number=8, headRefOid="8" * 40)],
                          runs={}, worktrees="", runs_error={"8" * 40: "API rate limit exceeded"})
        self.run_pass(s)
        self.run_pass(s)
        self.assertFalse(self.state_file()["seeded"].get("prs"))
        self.assertEqual(sum("first pass with no record" in l for l in self.report_lines()), 1, self.report_lines())
        # The list is read whole: #8, first read now, is in a digest, and the draft is not named again.
        n = len(Bridge.received)
        del s["runs_error"]
        self.run_pass(s)
        self.assertTrue(self.state_file()["seeded"].get("prs"))
        said = [l for l in self.report_lines(n) if "first pass with no record" in l]
        self.assertEqual(len(said), 1, self.report_lines(n))
        self.assertIn("#8 (norun)", said[0])
        self.assertNotIn("#7", said[0])

    def test_a_box_ticked_after_the_verdict_was_said_leads_at_once_and_once(self):
        blocked = lambda **kw: self.scripted(prs=[pr(updatedAt=ago(timedelta(minutes=1)), **kw)], runs={HEAD: [run("failure")]},
                                             jobs=jobs(**self.BLOCKED), worktrees="")
        ticked = "- [x] device: the phone shows it"
        self.run_pass(blocked(body="- [ ] device: the phone shows it"))
        self.assertEqual([l for l in self.report_lines() if "the reviewer blocked" in l and "first," not in l], self.report_lines())
        n = len(Bridge.received)
        self.run_pass(blocked(body=ticked))
        self.assertTrue(self.report_lines(n)[0].startswith("- first, Sam's device test is ticked and it is not merging: #7"), self.report_lines(n))
        n = len(Bridge.received)
        self.run_pass(blocked(body=ticked))
        self.run_pass(blocked(body=ticked, isDraft=True))
        self.assertFalse(any("the reviewer blocked" in l for l in self.report_lines(n)), self.report_lines(n))

    def test_a_leading_line_is_saved_when_the_pass_stops_before_it_ends(self):
        red = jobs(select="success", test="success", review_cap="success", codex="success", post_feedback="success",
                   reviewer_ran="success", review_gate="failure")
        ticked = pr(body="- [x] suite\n- [x] device: the phone shows it")
        # The PR after it has no head: a KeyError, which nothing inside the pass expects.
        p, _ = self.run_pass(self.scripted(prs=[ticked, {"number": 8, "isDraft": False}], runs={HEAD: [run("failure")]},
                                           jobs=red, worktrees=""))
        self.assertEqual(p.returncode, 0, p.stderr)
        got = self.report_lines()
        self.assertTrue(got[0].startswith("- first, Sam's device test is ticked and it is not merging: #7"), got)
        self.assertIn("the pass stopped early: KeyError", "\n".join(got))

    def test_a_leading_merge_refusal_is_saved_when_the_pass_stops_before_it_ends(self):
        ticked = pr(body="- [x] suite\n- [x] device: the phone shows it")
        p, _ = self.run_pass(self.scripted(prs=[ticked, {"number": 8, "isDraft": False}], worktrees="",
                                           merge_refused="the merge commit cannot be cleanly created"))
        self.assertEqual(p.returncode, 0, p.stderr)
        got = self.report_lines()
        self.assertTrue(got[0].startswith("- first, Sam's device test is ticked and it is not merging: #7: merge refused"), got)


if __name__ == "__main__":
    unittest.main()
