#!/usr/bin/env python3
"""Real-Git and fake-Cargo tests for scripts/update-loaf."""

from __future__ import annotations

import importlib.machinery
import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

SCRIPTS_DIR = Path(__file__).resolve().parent
UPDATE_SCRIPT = SCRIPTS_DIR / "update-loaf"
DEV_LOAF_SCRIPT = SCRIPTS_DIR / "dev-loaf"


def load_update_loaf():
    loader = importlib.machinery.SourceFileLoader("update_loaf", str(UPDATE_SCRIPT))
    spec = importlib.util.spec_from_loader("update_loaf", loader)
    assert spec is not None
    mod = importlib.util.module_from_spec(spec)
    sys.modules["update_loaf"] = mod
    loader.exec_module(mod)
    return mod


def run_git(cwd: Path, *args: str, check: bool = True) -> subprocess.CompletedProcess:
    env = os.environ.copy()
    env["GIT_TERMINAL_PROMPT"] = "0"
    return subprocess.run(
        ["git", *args],
        cwd=str(cwd),
        env=env,
        capture_output=True,
        check=check,
    )


def init_git_repo(path: Path, branch: str = "main") -> None:
    path.mkdir(parents=True, exist_ok=True)
    run_git(path, "init", "-b", branch)
    run_git(path, "config", "user.name", "Loaf Test")
    run_git(path, "config", "user.email", "test@example.invalid")


def create_fake_cargo(
    bin_dir: Path,
    sleep_secs: float = 0.0,
    fail_code: int = 0,
    audit_log: Path | None = None,
    mutate_source_file: Path | None = None,
    wait_flag_file: Path | None = None,
) -> Path:
    bin_dir.mkdir(parents=True, exist_ok=True)
    cargo = bin_dir / "cargo"
    script = f"""#!/usr/bin/env python3
import json, os, pathlib, sys, time

cwd = pathlib.Path.cwd()
audit_log = {repr(str(audit_log)) if audit_log else None}
mutate_file = {repr(str(mutate_source_file)) if mutate_source_file else None}
wait_flag = {repr(str(wait_flag_file)) if wait_flag_file else None}
sleep_secs = {sleep_secs!r}
fail_code = {fail_code!r}

if audit_log:
    with open(audit_log, "a", encoding="utf-8") as f:
        f.write(f"ENTER {{os.getpid()}} {{cwd}} {{time.time():.6f}}\\n")

if wait_flag:
    pathlib.Path(wait_flag).write_text(str(os.getpid()), encoding="utf-8")

if mutate_file:
    pathlib.Path(mutate_file).write_text("CONCURRENT_EDITOR_WRITE\\n", encoding="utf-8")

if sleep_secs > 0:
    time.sleep(sleep_secs)

if fail_code != 0:
    if audit_log:
        with open(audit_log, "a", encoding="utf-8") as f:
            f.write(f"EXIT {{os.getpid()}} {{cwd}} {{time.time():.6f}}\\n")
    sys.stderr.write("error[E0001]: simulated cargo build failure\\n")
    sys.exit(fail_code)

version_file = cwd / "VERSION"
version = version_file.read_text(encoding="utf-8").strip() if version_file.exists() else "unknown"
local_note = (cwd / "local_commit.txt").read_text(encoding="utf-8").strip() if (cwd / "local_commit.txt").exists() else ""
out_dir = cwd / "target" / "fake-cargo-out"
out_dir.mkdir(parents=True, exist_ok=True)
exe = out_dir / "loaf"
exe.write_text(f"#!/bin/sh\\necho VERSION={{version}} LOCAL={{local_note}}\\n", encoding="utf-8")
exe.chmod(0o755)

if audit_log:
    with open(audit_log, "a", encoding="utf-8") as f:
        f.write(f"EXIT {{os.getpid()}} {{cwd}} {{time.time():.6f}}\\n")

print(json.dumps({{
    "reason": "compiler-artifact",
    "target": {{"name": "loaf", "kind": ["bin"]}},
    "filenames": [str(exe)],
    "executable": str(exe),
}}))
"""
    cargo.write_text(script, encoding="utf-8")
    cargo.chmod(0o755)
    return cargo


class TestUpdateLoaf(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp(prefix="loaf-update-test-"))
        self.addCleanup(lambda: shutil.rmtree(self.tmp, ignore_errors=True))

    def setup_upstream_and_local(
        self,
        name: str = "case",
        upstream_version: str = "v1.1.0",
        tag_name: str | None = "v1.1.0",
    ) -> tuple[Path, Path, str, str]:
        """Create a bare upstream repo and a local checkout with dev-loaf + old binary."""
        seed = self.tmp / f"{name}-seed"
        bare = self.tmp / f"{name}-upstream.git"
        local = self.tmp / f"{name}-local"

        init_git_repo(seed, "main")
        (seed / "scripts").mkdir()
        shutil.copy2(DEV_LOAF_SCRIPT, seed / "scripts" / "dev-loaf")
        (seed / "scripts" / "dev-loaf").chmod(0o755)
        (seed / ".gitignore").write_text("target/\n*.ign\nign_dir/\n", encoding="utf-8")
        (seed / "VERSION").write_text("v1.0.0\n", encoding="utf-8")
        (seed / "same.txt").write_text("\n".join(f"line{i}" for i in range(1, 12)) + "\n", encoding="utf-8")
        (seed / "bin.dat").write_bytes(b"\x00\x01\x02\x03")
        (seed / "tool.sh").write_text("#!/bin/sh\necho base\n", encoding="utf-8")
        run_git(seed, "add", "-A")
        run_git(seed, "commit", "-m", "base v1.0.0")
        base_sha = run_git(seed, "rev-parse", "HEAD").stdout.decode().strip()

        run_git(seed, "clone", "--bare", str(seed), str(bare))
        subprocess.run(["git", "clone", str(bare), str(local)], check=True, capture_output=True)
        run_git(local, "config", "user.name", "Loaf Local")
        run_git(local, "config", "user.email", "local@example.invalid")

        # Advance upstream main (and optionally tag)
        (seed / "VERSION").write_text(f"{upstream_version}\n", encoding="utf-8")
        (seed / "same.txt").write_text(
            "\n".join([f"line{i}" for i in range(1, 11)] + [f"line11_{upstream_version}"]) + "\n",
            encoding="utf-8",
        )
        (seed / "upstream_added.txt").write_text("from upstream\n", encoding="utf-8")
        run_git(seed, "add", "-A")
        run_git(seed, "commit", "-m", f"upstream {upstream_version}")
        if tag_name:
            run_git(seed, "tag", "-a", tag_name, "-m", f"Release {tag_name}")
        run_git(seed, "push", str(bare), "main", "--tags")
        up_sha = run_git(seed, "rev-parse", "HEAD").stdout.decode().strip()

        launcher_dir = local / "target" / "dev-launcher"
        launcher_dir.mkdir(parents=True)
        old_bin = launcher_dir / "loaf"
        old_bin.write_text("#!/bin/sh\necho OLD_BINARY_V1\n", encoding="utf-8")
        old_bin.chmod(0o755)

        return bare, local, base_sha, up_sha

    def write_release_api_file(self, tag_name: str, prerelease: bool = False, draft: bool = False) -> str:
        api_file = self.tmp / f"release-{os.getpid()}-{time.time_ns()}.json"
        api_file.write_text(
            json.dumps({"tag_name": tag_name, "prerelease": prerelease, "draft": draft}),
            encoding="utf-8",
        )
        return api_file.as_uri()

    def create_fixture_updater_script(
        self,
        bare: Path | str,
        release_api_url: str | None = None,
    ) -> Path:
        """Create a fixture-local copy of update-loaf with test constants injected."""
        fixture_dir = Path(tempfile.mkdtemp(prefix="fixture-updater-", dir=self.tmp))
        src = UPDATE_SCRIPT.read_text(encoding="utf-8")
        src = src.replace(
            'UPSTREAM_REPO_URL = "https://github.com/m-uvex/loaf-fm.git"',
            f"UPSTREAM_REPO_URL = {repr(str(bare))}",
            1,
        )
        if release_api_url is not None:
            src = src.replace(
                'RELEASE_API_URL = "https://api.github.com/repos/m-uvex/loaf-fm/releases/latest"',
                f"RELEASE_API_URL = {repr(release_api_url)}",
                1,
            )
        src = src.replace(
            "SCRIPTS_DIR = Path(__file__).resolve().parent",
            f"SCRIPTS_DIR = Path({repr(str(SCRIPTS_DIR))})",
            1,
        )
        dest = fixture_dir / "update-loaf"
        dest.write_text(src, encoding="utf-8")
        dest.chmod(0o755)
        return dest

    def run_updater_cli(
        self,
        local: Path,
        channel: str,
        bare: Path | str,
        bin_dir: Path,
        release_api_url: str | None = None,
        extra_env: dict[str, str] | None = None,
        detach: bool = False,
    ) -> subprocess.CompletedProcess:
        env = os.environ.copy()
        env["PATH"] = f"{bin_dir}:{env['PATH']}"
        if extra_env:
            env.update(extra_env)
        script = self.create_fixture_updater_script(bare, release_api_url=release_api_url)
        cmd = [sys.executable, str(script), "--channel", channel, "--source-root", str(local)]
        if detach:
            cmd.append("--detach")
        return subprocess.run(cmd, env=env, capture_output=True, text=True, timeout=60)

    def assert_old_binary_intact(self, local: Path) -> None:
        out = subprocess.run([str(local / "target" / "dev-launcher" / "loaf")], capture_output=True, text=True, check=True)
        self.assertEqual(out.stdout.strip(), "OLD_BINARY_V1")

    def test_release_update_preserves_commits_staging_untracked_modes_symlinks_newlines_and_user_stash(self) -> None:
        bare, local, _, up_sha = self.setup_upstream_and_local("release-full", "v1.1.0", "v1.1.0")
        bin_dir = self.tmp / "bin-release"
        create_fake_cargo(bin_dir)

        # Unrelated user stash that must never be dropped or altered
        (local / "same.txt").write_text("unrelated_stash_content\n", encoding="utf-8")
        run_git(local, "stash", "push", "-m", "user personal stash")
        user_stash_oid = run_git(local, "rev-parse", "stash@{0}").stdout.decode().strip()

        # Local commit ahead of base (diverged from upstream)
        (local / "local_commit.txt").write_text("kept_commit", encoding="utf-8")
        run_git(local, "add", "local_commit.txt")
        run_git(local, "commit", "-m", "local feature")
        local_head_before = run_git(local, "rev-parse", "HEAD").stdout.decode().strip()

        # Staged changes: same.txt line1, binary edit, executable mode, symlink, newline filename
        (local / "same.txt").write_text(
            "\n".join(["line1_staged"] + [f"line{i}" for i in range(2, 12)]) + "\n",
            encoding="utf-8",
        )
        (local / "bin.dat").write_bytes(b"\x00\xff\x02\x03")
        (local / "tool.sh").chmod(0o755)
        os.symlink("tool.sh", local / "sym_staged")
        nl_name = "space and\nnewline.txt"
        (local / nl_name).write_text("staged_nl\n", encoding="utf-8")
        run_git(local, "add", "same.txt", "bin.dat", "tool.sh", "sym_staged", nl_name)

        # Unstaged changes on same files
        (local / "same.txt").write_text(
            "\n".join(["line1_staged", "line2_unstaged"] + [f"line{i}" for i in range(3, 12)]) + "\n",
            encoding="utf-8",
        )
        (local / "bin.dat").write_bytes(b"\x00\xff\xfe\x03")
        (local / nl_name).write_text("staged_nl\nunstaged_nl\n", encoding="utf-8")

        # Untracked regular, binary/executable, symlink, newline filename, and ignored file
        (local / "untracked_bin.dat").write_bytes(b"\x89PNG\r\n\x1a\n")
        (local / "untracked_bin.dat").chmod(0o755)
        os.symlink("local_commit.txt", local / "untracked_sym")
        (local / "untracked space\nnl.txt").write_text("u_nl\n", encoding="utf-8")
        (local / "keep.ign").write_text("ignored-secret\n", encoding="utf-8")

        api_url = self.write_release_api_file("v1.1.0")
        proc = self.run_updater_cli(local, "release", bare, bin_dir, release_api_url=api_url)
        self.assertEqual(proc.returncode, 0, f"stdout={proc.stdout}\nstderr={proc.stderr}")

        # Ancestry includes both local commit and upstream release commit
        self.assertEqual(run_git(local, "merge-base", "--is-ancestor", local_head_before, "HEAD", check=False).returncode, 0)
        self.assertEqual(run_git(local, "merge-base", "--is-ancestor", up_sha, "HEAD", check=False).returncode, 0)

        # Staged vs unstaged separation preserved on same.txt and newline file
        cached_same = run_git(local, "diff", "--cached", "--", "same.txt").stdout.decode()
        unstaged_same = run_git(local, "diff", "--", "same.txt").stdout.decode()
        self.assertIn("+line1_staged", cached_same)
        self.assertNotIn("line2_unstaged", cached_same)
        self.assertIn("+line2_unstaged", unstaged_same)

        cached_nl = run_git(local, "diff", "--cached", "--", nl_name).stdout.decode()
        unstaged_nl = run_git(local, "diff", "--", nl_name).stdout.decode()
        self.assertIn("+staged_nl", cached_nl)
        self.assertNotIn("unstaged_nl", cached_nl)
        self.assertIn("+unstaged_nl", unstaged_nl)

        # Binary, executable mode, symlinks, untracked, ignored preserved
        self.assertEqual((local / "bin.dat").read_bytes(), b"\x00\xff\xfe\x03")
        self.assertEqual(os.stat(local / "tool.sh").st_mode & 0o777, 0o755)
        self.assertTrue(os.path.islink(local / "sym_staged"))
        self.assertEqual(os.readlink(local / "sym_staged"), "tool.sh")
        self.assertEqual((local / "untracked_bin.dat").read_bytes(), b"\x89PNG\r\n\x1a\n")
        self.assertEqual(os.stat(local / "untracked_bin.dat").st_mode & 0o777, 0o755)
        self.assertTrue(os.path.islink(local / "untracked_sym"))
        self.assertEqual(os.readlink(local / "untracked_sym"), "local_commit.txt")
        self.assertEqual((local / "untracked space\nnl.txt").read_text(encoding="utf-8"), "u_nl\n")
        self.assertEqual((local / "keep.ign").read_text(encoding="utf-8"), "ignored-secret\n")

        # Unrelated user stash is intact and updater dropped only its own stash
        stash_list = run_git(local, "stash", "list", "--format=%H").stdout.decode().splitlines()
        self.assertEqual(stash_list, [user_stash_oid])

        # Published binary reflects merged upstream + local commit
        out = subprocess.run([str(local / "target" / "dev-launcher" / "loaf")], capture_output=True, text=True, check=True)
        self.assertIn("VERSION=v1.1.0 LOCAL=kept_commit", out.stdout)

        # Owned updater refs and temporary worktrees cleaned up
        owned_refs = run_git(local, "for-each-ref", "refs/loaf-updater").stdout.decode().strip()
        self.assertEqual(owned_refs, "")
        wt_list = run_git(local, "worktree", "list", "--porcelain").stdout.decode()
        self.assertEqual(wt_list.count("worktree "), 1)

        # Status file reflects succeeded state and pinned fields
        status = json.loads((local / "target" / "dev-launcher" / "update-status.json").read_text(encoding="utf-8"))
        for field in (
            "state", "channel", "stage", "message", "conflicts", "backup",
            "operation_id", "pid", "pid_start_ticks", "original_head",
            "original_branch", "candidate_path", "target_commit",
        ):
            self.assertIn(field, status)
        self.assertEqual(status["state"], "succeeded")
        self.assertEqual(status["channel"], "release")
        self.assertEqual(status["original_branch"], "main")
        self.assertIsNone(status["backup"])

    def test_main_channel_success_preserves_configured_remote(self) -> None:
        bare, local, _, up_sha = self.setup_upstream_and_local("main-chan", "v1.2.0-dev", None)
        run_git(local, "remote", "set-url", "origin", "https://example.invalid/custom-origin.git")
        bin_dir = self.tmp / "bin-main"
        create_fake_cargo(bin_dir)

        proc = self.run_updater_cli(local, "main", bare, bin_dir)
        self.assertEqual(proc.returncode, 0, f"stdout={proc.stdout}\nstderr={proc.stderr}")
        self.assertEqual(run_git(local, "rev-parse", "HEAD").stdout.decode().strip(), up_sha)
        self.assertEqual(
            run_git(local, "remote", "get-url", "origin").stdout.decode().strip(),
            "https://example.invalid/custom-origin.git",
        )
        out = subprocess.run([str(local / "target" / "dev-launcher" / "loaf")], capture_output=True, text=True, check=True)
        self.assertIn("VERSION=v1.2.0-dev", out.stdout)

    def test_already_included_release_no_downgrade_and_rebuilds(self) -> None:
        bare, local, _, up_sha = self.setup_upstream_and_local("already-inc", "v1.1.0", "v1.1.0")
        bin_dir = self.tmp / "bin-already"
        create_fake_cargo(bin_dir)

        # Local has already merged v1.1.0 and added a newer local commit + dirty change
        run_git(local, "fetch", str(bare), "refs/tags/v1.1.0")
        run_git(local, "merge", "--ff-only", up_sha)
        (local / "local_commit.txt").write_text("newer_than_release", encoding="utf-8")
        (local / "VERSION").write_text("v1.2.0-local\n", encoding="utf-8")
        run_git(local, "add", "local_commit.txt", "VERSION")
        run_git(local, "commit", "-m", "newer local work")
        newer_head = run_git(local, "rev-parse", "HEAD").stdout.decode().strip()

        (local / "same.txt").write_text("local_dirty_preserved\n", encoding="utf-8")

        api_url = self.write_release_api_file("v1.1.0")
        proc = self.run_updater_cli(local, "release", bare, bin_dir, release_api_url=api_url)
        self.assertEqual(proc.returncode, 0, f"stdout={proc.stdout}\nstderr={proc.stderr}")

        # Must never downgrade or drop newer local commit
        self.assertEqual(run_git(local, "rev-parse", "HEAD").stdout.decode().strip(), newer_head)
        self.assertEqual((local / "same.txt").read_text(encoding="utf-8"), "local_dirty_preserved\n")
        status = json.loads((local / "target" / "dev-launcher" / "update-status.json").read_text(encoding="utf-8"))
        self.assertEqual(status["state"], "succeeded")
        self.assertIn("already included", status["message"].lower())
        out = subprocess.run([str(local / "target" / "dev-launcher" / "loaf")], capture_output=True, text=True, check=True)
        self.assertIn("VERSION=v1.2.0-local LOCAL=newer_than_release", out.stdout)

    def test_release_validation_and_invalid_channel_rejection(self) -> None:
        bare, local, base_sha, _ = self.setup_upstream_and_local("bad-meta", "v1.1.0", "v1.1.0")
        bin_dir = self.tmp / "bin-meta"
        create_fake_cargo(bin_dir)

        proc = self.run_updater_cli(local, "nightly", bare, bin_dir)
        self.assertNotEqual(proc.returncode, 0)

        for bad_api in (
            self.write_release_api_file("v1.1.0-rc1", prerelease=True),
            self.write_release_api_file("v1.1.0", draft=True),
            self.write_release_api_file("../evil"),
            self.write_release_api_file("-badflag"),
            "file:///nonexistent/release.json",
        ):
            proc = self.run_updater_cli(local, "release", bare, bin_dir, release_api_url=bad_api)
            self.assertNotEqual(proc.returncode, 0)
            self.assertEqual(run_git(local, "rev-parse", "HEAD").stdout.decode().strip(), base_sha)
            self.assert_old_binary_intact(local)

    def test_merge_conflict_preserves_source_and_old_binary(self) -> None:
        bare, local, _, _ = self.setup_upstream_and_local("merge-conflict", "v1.1.0", "v1.1.0")
        bin_dir = self.tmp / "bin-mc"
        create_fake_cargo(bin_dir)

        # Local commit edits line11 differently from upstream
        (local / "same.txt").write_text(
            "\n".join([f"line{i}" for i in range(1, 11)] + ["line11_local_conflict"]) + "\n",
            encoding="utf-8",
        )
        run_git(local, "add", "same.txt")
        run_git(local, "commit", "-m", "conflicting local commit")
        head_before = run_git(local, "rev-parse", "HEAD").stdout.decode().strip()

        (local / "untracked_keep.txt").write_text("keepme\n", encoding="utf-8")

        api_url = self.write_release_api_file("v1.1.0")
        proc = self.run_updater_cli(local, "release", bare, bin_dir, release_api_url=api_url)
        self.assertNotEqual(proc.returncode, 0)

        self.assertEqual(run_git(local, "rev-parse", "HEAD").stdout.decode().strip(), head_before)
        self.assertEqual((local / "untracked_keep.txt").read_text(encoding="utf-8"), "keepme\n")
        self.assert_old_binary_intact(local)

        status = json.loads((local / "target" / "dev-launcher" / "update-status.json").read_text(encoding="utf-8"))
        self.assertEqual(status["state"], "failed")
        self.assertEqual(status["stage"], "merge")
        self.assertIn("same.txt", status["conflicts"])

    def test_overlay_staged_vs_unstaged_conflict_preserves_layers_and_binary(self) -> None:
        bare, local, base_sha, _ = self.setup_upstream_and_local("overlay-conflict", "v1.1.0", "v1.1.0")
        bin_dir = self.tmp / "bin-ov"
        create_fake_cargo(bin_dir)

        # Staged clean edit on line1, unstaged conflicting edit on line11
        (local / "same.txt").write_text(
            "\n".join(["line1_staged"] + [f"line{i}" for i in range(2, 12)]) + "\n",
            encoding="utf-8",
        )
        run_git(local, "add", "same.txt")
        (local / "same.txt").write_text(
            "\n".join(["line1_staged"] + [f"line{i}" for i in range(2, 11)] + ["line11_unstaged_conflict"]) + "\n",
            encoding="utf-8",
        )

        api_url = self.write_release_api_file("v1.1.0")
        proc = self.run_updater_cli(local, "release", bare, bin_dir, release_api_url=api_url)
        self.assertNotEqual(proc.returncode, 0)

        self.assertEqual(run_git(local, "rev-parse", "HEAD").stdout.decode().strip(), base_sha)
        self.assertIn("+line1_staged", run_git(local, "diff", "--cached", "--", "same.txt").stdout.decode())
        self.assertIn("+line11_unstaged_conflict", run_git(local, "diff", "--", "same.txt").stdout.decode())
        self.assert_old_binary_intact(local)

        status = json.loads((local / "target" / "dev-launcher" / "update-status.json").read_text(encoding="utf-8"))
        self.assertEqual(status["state"], "failed")
        self.assertEqual(status["stage"], "overlay")
        self.assertIn("same.txt", status["conflicts"])

    def test_untracked_and_ignored_file_dir_symlink_collisions(self) -> None:
        # Subcase A: incoming tracked file collides with local untracked file, untracked symlink->dir,
        # untracked dir-vs-file, ignored file, and ignored dir-vs-file.
        seed = self.tmp / "col-seed"
        bare = self.tmp / "col-up.git"
        local = self.tmp / "col-local"
        init_git_repo(seed, "main")
        (seed / "scripts").mkdir()
        shutil.copy2(DEV_LOAF_SCRIPT, seed / "scripts" / "dev-loaf")
        (seed / "scripts" / "dev-loaf").chmod(0o755)
        (seed / ".gitignore").write_text("target/\n*.ign\nign_dir/\n", encoding="utf-8")
        (seed / "VERSION").write_text("v1.0.0\n", encoding="utf-8")
        run_git(seed, "add", "-A")
        run_git(seed, "commit", "-m", "base")
        run_git(seed, "clone", "--bare", str(seed), str(bare))
        subprocess.run(["git", "clone", str(bare), str(local)], check=True, capture_output=True)

        # Upstream adds conflicting paths of multiple shapes
        (seed / "u_file.txt").write_text("up\n", encoding="utf-8")
        (seed / "u_sym_as_dir").mkdir()
        (seed / "u_sym_as_dir" / "child.txt").write_text("up\n", encoding="utf-8")
        (seed / "u_dir_as_file").write_text("up_file\n", encoding="utf-8")
        (seed / "secret.ign").write_text("tracked_up\n", encoding="utf-8")
        (seed / "ign_dir").write_text("tracked_file_where_ign_dir_was\n", encoding="utf-8")
        run_git(seed, "add", "-f", "-A")
        run_git(seed, "commit", "-m", "upstream collisions")
        run_git(seed, "push", str(bare), "main")

        launcher_dir = local / "target" / "dev-launcher"
        launcher_dir.mkdir(parents=True)
        (launcher_dir / "loaf").write_text("#!/bin/sh\necho OLD_BINARY_V1\n", encoding="utf-8")
        (launcher_dir / "loaf").chmod(0o755)

        # Create colliding local untracked + ignored objects
        (local / "u_file.txt").write_text("local_untracked\n", encoding="utf-8")
        os.symlink("u_file.txt", local / "u_sym_as_dir")
        (local / "u_dir_as_file").mkdir()
        (local / "u_dir_as_file" / "keep.txt").write_text("local_in_dir\n", encoding="utf-8")
        (local / "secret.ign").write_text("local_ignored\n", encoding="utf-8")
        (local / "ign_dir").mkdir()
        (local / "ign_dir" / "keep.ign").write_text("ignored_in_dir\n", encoding="utf-8")
        # Unrelated ignored build cache directory (should not be recursively scanned or touched)
        (local / "target" / "huge_cache" / "sub").mkdir(parents=True)
        (local / "target" / "huge_cache" / "sub" / "blob").write_bytes(b"cache")

        bin_dir = self.tmp / "bin-col"
        create_fake_cargo(bin_dir)

        proc = self.run_updater_cli(local, "main", bare, bin_dir)
        self.assertNotEqual(proc.returncode, 0)

        # Every local untracked/ignored item and old binary must be untouched
        self.assertEqual((local / "u_file.txt").read_text(encoding="utf-8"), "local_untracked\n")
        self.assertTrue(os.path.islink(local / "u_sym_as_dir"))
        self.assertEqual((local / "u_dir_as_file" / "keep.txt").read_text(encoding="utf-8"), "local_in_dir\n")
        self.assertEqual((local / "secret.ign").read_text(encoding="utf-8"), "local_ignored\n")
        self.assertEqual((local / "ign_dir" / "keep.ign").read_text(encoding="utf-8"), "ignored_in_dir\n")
        self.assert_old_binary_intact(local)

        status = json.loads((launcher_dir / "update-status.json").read_text(encoding="utf-8"))
        self.assertEqual(status["state"], "failed")
        for expected in ("u_file.txt", "u_sym_as_dir", "u_dir_as_file", "secret.ign", "ign_dir"):
            self.assertIn(expected, status["conflicts"])

    def test_failed_fetch_build_and_publish_preserve_source_backup_and_old_binary(self) -> None:
        bare, local, base_sha, _ = self.setup_upstream_and_local("failures", "v1.1.0", "v1.1.0")
        (local / "tool.sh").write_text("#!/bin/sh\necho dirty_local\n", encoding="utf-8")

        # 1. Failed fetch
        bin_dir_ok = self.tmp / "bin-ok"
        create_fake_cargo(bin_dir_ok)
        proc = self.run_updater_cli(local, "main", self.tmp / "nonexistent.git", bin_dir_ok)
        self.assertNotEqual(proc.returncode, 0)
        self.assertEqual(run_git(local, "rev-parse", "HEAD").stdout.decode().strip(), base_sha)
        self.assertEqual((local / "tool.sh").read_text(encoding="utf-8"), "#!/bin/sh\necho dirty_local\n")
        self.assert_old_binary_intact(local)

        # 2. Failed Cargo build
        bin_dir_fail = self.tmp / "bin-fail"
        create_fake_cargo(bin_dir_fail, fail_code=101)
        proc = self.run_updater_cli(local, "main", bare, bin_dir_fail)
        self.assertNotEqual(proc.returncode, 0)
        status = json.loads((local / "target" / "dev-launcher" / "update-status.json").read_text(encoding="utf-8"))
        self.assertEqual(status["stage"], "build")
        self.assertEqual(run_git(local, "rev-parse", "HEAD").stdout.decode().strip(), base_sha)
        self.assert_old_binary_intact(local)

        # 3. Failed publish retains backup stash + journal and keeps old binary active
        update_mod = load_update_loaf()
        old_path = os.environ["PATH"]
        try:
            os.environ["PATH"] = f"{bin_dir_ok}:{old_path}"
            rc = update_mod.run_update(
                "main",
                local,
                upstream_url=str(bare),
                publish_fn=mock.Mock(side_effect=OSError("Simulated disk full on publish")),
            )
        finally:
            os.environ["PATH"] = old_path
        self.assertNotEqual(rc, 0)
        self.assert_old_binary_intact(local)
        status = json.loads((local / "target" / "dev-launcher" / "update-status.json").read_text(encoding="utf-8"))
        self.assertEqual(status["stage"], "publish")
        self.assertIsNotNone(status["backup"])
        backup_oid = status["backup"]["stash_oid"]
        self.assertTrue(backup_oid)
        self.assertIn(backup_oid, run_git(local, "stash", "list", "--format=%H").stdout.decode().splitlines())

    def test_concurrent_original_source_edit_during_build_aborts_cleanly(self) -> None:
        bare, local, base_sha, _ = self.setup_upstream_and_local("concurrent-edit", "v1.1.0", "v1.1.0")
        bin_dir = self.tmp / "bin-conc"
        edited_file = local / "tool.sh"
        create_fake_cargo(bin_dir, mutate_source_file=edited_file)

        proc = self.run_updater_cli(local, "main", bare, bin_dir)
        self.assertNotEqual(proc.returncode, 0)

        # Concurrent edit must NOT be reset or overwritten; HEAD unchanged; old binary active
        self.assertEqual(edited_file.read_text(encoding="utf-8"), "CONCURRENT_EDITOR_WRITE\n")
        self.assertEqual(run_git(local, "rev-parse", "HEAD").stdout.decode().strip(), base_sha)
        self.assert_old_binary_intact(local)
        status = json.loads((local / "target" / "dev-launcher" / "update-status.json").read_text(encoding="utf-8"))
        self.assertEqual(status["stage"], "verify_source")

    def test_locks_reject_duplicate_and_serialize_manual_build_with_shared_cargo_target_dir(self) -> None:
        bare, local, _, up_sha = self.setup_upstream_and_local("locks", "v1.1.0", "v1.1.0")
        shared_target = self.tmp / "shared-cargo-target"
        shared_target.mkdir()
        audit_log = self.tmp / "build-audit.log"
        wait_flag = self.tmp / "cargo-entered.flag"
        bin_dir = self.tmp / "bin-locks"
        create_fake_cargo(bin_dir, sleep_secs=0.7, audit_log=audit_log, wait_flag_file=wait_flag)

        fixture_updater = self.create_fixture_updater_script(bare)

        env = os.environ.copy()
        env["PATH"] = f"{bin_dir}:{env['PATH']}"
        env["CARGO_TARGET_DIR"] = str(shared_target)

        p_update1 = subprocess.Popen(
            [sys.executable, str(fixture_updater), "--channel", "main", "--source-root", str(local)],
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )

        # Wait until update #1 enters candidate cargo build (holding common updater + original build + candidate build locks)
        deadline = time.time() + 10.0
        while not wait_flag.exists() and time.time() < deadline:
            time.sleep(0.05)
        self.assertTrue(wait_flag.exists(), "Update #1 did not reach candidate cargo build")

        # Duplicate update must be rejected immediately without touching update #1's status
        p_dup = subprocess.run(
            [sys.executable, str(fixture_updater), "--channel", "main", "--source-root", str(local)],
            env=env,
            capture_output=True,
            text=True,
            timeout=10,
        )
        self.assertNotEqual(p_dup.returncode, 0)
        self.assertIn("already in progress", p_dup.stderr)

        # Manual dev-loaf build on original checkout must serialize behind update #1 without deadlocking
        p_manual = subprocess.Popen(
            [sys.executable, str(local / "scripts" / "dev-loaf"), "build"],
            cwd=str(local),
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )

        out1, err1 = p_update1.communicate(timeout=20)
        out_m, err_m = p_manual.communicate(timeout=20)
        self.assertEqual(p_update1.returncode, 0, f"update1 failed: {out1}\n{err1}")
        self.assertEqual(p_manual.returncode, 0, f"manual build failed: {out_m}\n{err_m}")
        self.assertEqual(run_git(local, "rev-parse", "HEAD").stdout.decode().strip(), up_sha)

        # Audit log proves candidate build exited before manual build entered (no overlap, distinct cwd)
        events = [line.split() for line in audit_log.read_text(encoding="utf-8").splitlines()]
        self.assertEqual(len(events), 4, f"Unexpected audit events: {events}")
        self.assertEqual(events[0][0], "ENTER")
        self.assertEqual(events[1][0], "EXIT")
        self.assertEqual(events[2][0], "ENTER")
        self.assertEqual(events[3][0], "EXIT")
        self.assertNotEqual(events[0][2], str(local))  # candidate worktree != source_root
        self.assertEqual(events[2][2], str(local))     # manual build in source_root
        self.assertLessEqual(float(events[1][3]), float(events[2][3]))

    def test_preflight_rejects_detached_existing_op_and_submodules(self) -> None:
        bare, local, base_sha, _ = self.setup_upstream_and_local("preflight", "v1.1.0", "v1.1.0")
        bin_dir = self.tmp / "bin-pf"
        create_fake_cargo(bin_dir)

        # 1. Existing Git operation marker
        merge_head = local / ".git" / "MERGE_HEAD"
        merge_head.write_text(f"{base_sha}\n", encoding="utf-8")
        proc = self.run_updater_cli(local, "main", bare, bin_dir)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("MERGE_HEAD", proc.stderr)
        merge_head.unlink()

        # 2. Detached HEAD
        run_git(local, "checkout", "--detach", base_sha)
        proc = self.run_updater_cli(local, "main", bare, bin_dir)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("Detached HEAD", proc.stderr)
        run_git(local, "checkout", "main")

        # 3. Submodule (.gitmodules)
        (local / ".gitmodules").write_text("[submodule \"x\"]\n\tpath = x\n\turl = https://example.invalid/x.git\n", encoding="utf-8")
        proc = self.run_updater_cli(local, "main", bare, bin_dir)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("submodule", proc.stderr.lower())
        (local / ".gitmodules").unlink()

        # 4. Non-source directory and missing cargo
        non_source = self.tmp / "not-a-repo"
        non_source.mkdir()
        proc = self.run_updater_cli(non_source, "main", bare, bin_dir)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("not a source-managed", proc.stderr)

        proc_nocargo = subprocess.run(
            [sys.executable, str(UPDATE_SCRIPT), "--channel", "main", "--source-root", str(local)],
            env={"PATH": "/bin:/usr/bin"},
            capture_output=True,
            text=True,
            timeout=10,
        )
        self.assertNotEqual(proc_nocargo.returncode, 0)
        self.assertIn("cargo", proc_nocargo.stderr.lower())

    def test_interrupted_integration_restore_failure_and_stale_pid_identity(self) -> None:
        bare, local, base_sha, up_sha = self.setup_upstream_and_local("recover", "v1.1.0", "v1.1.0")
        bin_dir = self.tmp / "bin-rec"
        create_fake_cargo(bin_dir)

        # User pre-existing unrelated stash
        (local / "tool.sh").write_text("#!/bin/sh\necho user_unrelated_stash\n", encoding="utf-8")
        run_git(local, "stash", "push", "-m", "unrelated user stash")
        user_stash_oid = run_git(local, "rev-parse", "stash@{0}").stdout.decode().strip()

        # Active local dirty change (non-conflicting with upstream)
        (local / "tool.sh").write_text("#!/bin/sh\necho active_dirty_change\n", encoding="utf-8")
        (local / "untracked_note.txt").write_text("keep_untracked\n", encoding="utf-8")

        # Wrap git to SIGKILL the updater right after stash push during final `merge --ff-only`
        real_git = shutil.which("git")
        assert real_git is not None
        wrap_dir = self.tmp / "wrap-git"
        wrap_dir.mkdir()
        git_wrap = wrap_dir / "git"
        git_wrap.write_text(
            f"""#!/usr/bin/env python3
import os, signal, sys
args = sys.argv[1:]
if "merge" in args and "--ff-only" in args:
    os.kill(os.getppid(), signal.SIGKILL)
os.execv({repr(real_git)}, ["git", *args])
""",
            encoding="utf-8",
        )
        git_wrap.chmod(0o755)

        fixture_updater = self.create_fixture_updater_script(bare)
        env = os.environ.copy()
        env["PATH"] = f"{wrap_dir}:{bin_dir}:{env['PATH']}"
        killed_proc = subprocess.run(
            [sys.executable, str(fixture_updater), "--channel", "main", "--source-root", str(local)],
            env=env,
            capture_output=True,
            text=True,
            timeout=30,
        )
        self.assertEqual(killed_proc.returncode, -9)

        # Old binary still active; journal + backup stash + unrelated user stash preserved
        self.assert_old_binary_intact(local)
        journal_path = local / ".git" / "loaf-updater-journal.json"
        self.assertTrue(journal_path.exists())
        journal = json.loads(journal_path.read_text(encoding="utf-8"))
        backup_oid = journal["stash_oid"]
        self.assertTrue(backup_oid)
        stashes = run_git(local, "stash", "list", "--format=%H").stdout.decode().splitlines()
        self.assertIn(backup_oid, stashes)
        self.assertIn(user_stash_oid, stashes)

        # Re-running updater must refuse auto-replay and report exact recovery info
        proc2 = self.run_updater_cli(local, "main", bare, bin_dir)
        self.assertNotEqual(proc2.returncode, 0)
        status2 = json.loads((local / "target" / "dev-launcher" / "update-status.json").read_text(encoding="utf-8"))
        self.assertEqual(status2["stage"], "recovery_required")
        self.assertEqual(status2["backup"]["stash_oid"], backup_oid)
        self.assertIn(backup_oid, status2["message"])
        # Stashes still untouched
        stashes2 = run_git(local, "stash", "list", "--format=%H").stdout.decode().splitlines()
        self.assertIn(backup_oid, stashes2)
        self.assertIn(user_stash_oid, stashes2)

        # Also test stale PID identity detection against a live unrelated process
        update_mod = load_update_loaf()
        sleeper = subprocess.Popen(["sleep", "5"])
        try:
            real_ticks = update_mod.get_pid_start_ticks(sleeper.pid)
            self.assertIsNotNone(real_ticks)
            self.assertTrue(update_mod.is_process_alive(sleeper.pid, real_ticks))
            self.assertFalse(update_mod.is_process_alive(sleeper.pid, real_ticks + 12345))
        finally:
            sleeper.terminate()
            sleeper.wait(timeout=5)

    def test_sigkill_before_capturing_stash_oid_recovers_via_marker(self) -> None:
        bare, local, _, _ = self.setup_upstream_and_local("recover-marker", "v1.1.0", "v1.1.0")
        bin_dir = self.tmp / "bin-recm"
        create_fake_cargo(bin_dir)
        (local / "tool.sh").write_text("#!/bin/sh\necho active_dirty_before_oid\n", encoding="utf-8")

        real_git = shutil.which("git")
        assert real_git is not None
        wrap_dir = self.tmp / "wrap-git-marker"
        wrap_dir.mkdir()
        git_wrap = wrap_dir / "git"
        git_wrap.write_text(
            f"""#!/usr/bin/env python3
import os, signal, sys
args = sys.argv[1:]
# SIGKILL right after `git stash push` when updater calls `git stash list` to capture stash_oid
if len(args) >= 2 and args[0] == "stash" and args[1] == "list":
    os.kill(os.getppid(), signal.SIGKILL)
os.execv({repr(real_git)}, ["git", *args])
""",
            encoding="utf-8",
        )
        git_wrap.chmod(0o755)

        fixture_updater = self.create_fixture_updater_script(bare)
        env = os.environ.copy()
        env["PATH"] = f"{wrap_dir}:{bin_dir}:{env['PATH']}"
        killed_proc = subprocess.run(
            [sys.executable, str(fixture_updater), "--channel", "main", "--source-root", str(local)],
            env=env,
            capture_output=True,
            text=True,
            timeout=30,
        )
        self.assertEqual(killed_proc.returncode, -9)

        journal = json.loads((local / ".git" / "loaf-updater-journal.json").read_text(encoding="utf-8"))
        self.assertIsNone(journal["stash_oid"])
        self.assertTrue(journal["stash_marker"].startswith("loaf-update:"))

        proc2 = self.run_updater_cli(local, "main", bare, bin_dir)
        self.assertNotEqual(proc2.returncode, 0)
        status2 = json.loads((local / "target" / "dev-launcher" / "update-status.json").read_text(encoding="utf-8"))
        self.assertEqual(status2["stage"], "recovery_required")
        recovered_oid = status2["backup"]["stash_oid"]
        self.assertTrue(recovered_oid)
        self.assertIn(recovered_oid, run_git(local, "stash", "list", "--format=%H").stdout.decode().splitlines())
        self.assert_old_binary_intact(local)

    def test_final_stash_apply_failure_retains_backup_and_old_binary(self) -> None:
        bare, local, _, _ = self.setup_upstream_and_local("restore-fail", "v1.1.0", "v1.1.0")
        bin_dir = self.tmp / "bin-rf"
        create_fake_cargo(bin_dir)
        (local / "tool.sh").write_text("#!/bin/sh\necho dirty_before_restore_fail\n", encoding="utf-8")

        real_git = shutil.which("git")
        assert real_git is not None
        wrap_dir = self.tmp / "wrap-git-rf"
        wrap_dir.mkdir()
        git_wrap = wrap_dir / "git"
        git_wrap.write_text(
            f"""#!/usr/bin/env python3
import os, sys
args = sys.argv[1:]
# Fail only on the final restore in local (not candidate worktree)
if "stash" in args and "apply" in args and "--index" in args and os.getcwd() == {repr(str(local.resolve()))}:
    sys.stderr.write("error: simulated final stash restore failure in same.txt\\n")
    sys.exit(1)
os.execv({repr(real_git)}, ["git", *args])
""",
            encoding="utf-8",
        )
        git_wrap.chmod(0o755)

        proc = self.run_updater_cli(
            local,
            "main",
            bare,
            bin_dir,
            extra_env={"PATH": f"{wrap_dir}:{bin_dir}:{os.environ['PATH']}"},
        )
        self.assertNotEqual(proc.returncode, 0)
        self.assert_old_binary_intact(local)
        status = json.loads((local / "target" / "dev-launcher" / "update-status.json").read_text(encoding="utf-8"))
        self.assertEqual(status["stage"], "restore")
        self.assertIsNotNone(status["backup"])
        backup_oid = status["backup"]["stash_oid"]
        self.assertIn(backup_oid, run_git(local, "stash", "list", "--format=%H").stdout.decode().splitlines())

    def test_session_detached_helper_survives_parent_and_pipe_closure(self) -> None:
        bare, local, _, up_sha = self.setup_upstream_and_local("detach", "v1.1.0", "v1.1.0")
        bin_dir = self.tmp / "bin-detach"
        create_fake_cargo(bin_dir, sleep_secs=0.5)

        fixture_updater = self.create_fixture_updater_script(bare)
        env = os.environ.copy()
        env["PATH"] = f"{bin_dir}:{env['PATH']}"

        # Parent spawns --detach over a pipe and immediately closes pipe and exits
        launcher_py = self.tmp / "gui_parent.py"
        launcher_py.write_text(
            f"""#!/usr/bin/env python3
import subprocess, sys
p = subprocess.Popen(
    [sys.executable, {repr(str(fixture_updater))}, "--channel", "main", "--source-root", {repr(str(local))}, "--detach"],
    stdout=subprocess.PIPE,
    stderr=subprocess.PIPE,
    text=True,
)
out, _ = p.communicate(timeout=10)
print(out.strip())
""",
            encoding="utf-8",
        )
        parent = subprocess.run([sys.executable, str(launcher_py)], env=env, capture_output=True, text=True, check=True)
        info = json.loads(parent.stdout.strip())
        detached_pid = info["detached_pid"]
        log_path = Path(info["log_path"])

        # Verify detached worker runs in its own session (setsid) while still executing
        self.assertEqual(os.getsid(detached_pid), detached_pid)
        self.assertNotEqual(detached_pid, os.getpid())

        # Detached worker should be in its own session (setsid) and complete after parent exited
        deadline = time.time() + 15.0
        status_file = local / "target" / "dev-launcher" / "update-status.json"
        final_status = None
        while time.time() < deadline:
            if status_file.exists():
                try:
                    data = json.loads(status_file.read_text(encoding="utf-8"))
                    if data.get("state") in ("succeeded", "failed"):
                        final_status = data
                        break
                except json.JSONDecodeError:
                    pass
            time.sleep(0.05)

        self.assertIsNotNone(final_status, "Detached helper did not finish after parent/pipe closed")
        assert final_status is not None
        self.assertEqual(final_status["state"], "succeeded", f"Detached helper failed: {final_status}")
        self.assertEqual(final_status["pid"], detached_pid)
        self.assertEqual(run_git(local, "rev-parse", "HEAD").stdout.decode().strip(), up_sha)
        self.assertTrue(log_path.exists())
        self.assertIn("Succeeded:", log_path.read_text(encoding="utf-8"))

    def test_snapshot_race_aborts_before_fetch_or_integration(self) -> None:
        """F1: editor save or branch/commit change during snapshot capture aborts at preflight."""
        bare, local, base_sha, _ = self.setup_upstream_and_local("snap-race", "v1.1.0", "v1.1.0")
        bin_dir = self.tmp / "bin-sr"
        create_fake_cargo(bin_dir)
        (local / "tool.sh").write_text("#!/bin/sh\necho before_race\n", encoding="utf-8")

        update_mod = load_update_loaf()
        orig_snapshot_untracked = update_mod._snapshot_untracked
        old_path = os.environ["PATH"]

        # Subcase A: editor write during _snapshot_untracked
        def race_editor(path: Path):
            snap = orig_snapshot_untracked(path)
            (path / "tool.sh").write_text("#!/bin/sh\necho editor_save_during_snapshot\n", encoding="utf-8")
            return snap

        try:
            os.environ["PATH"] = f"{bin_dir}:{old_path}"
            with mock.patch.object(update_mod, "_snapshot_untracked", side_effect=race_editor):
                rc = update_mod.run_update("main", local, upstream_url=str(bare))
        finally:
            os.environ["PATH"] = old_path

        self.assertNotEqual(rc, 0)
        self.assertEqual(run_git(local, "rev-parse", "HEAD").stdout.decode().strip(), base_sha)
        self.assertEqual((local / "tool.sh").read_text(encoding="utf-8"), "#!/bin/sh\necho editor_save_during_snapshot\n")
        self.assert_old_binary_intact(local)
        self.assertFalse((local / ".git" / "loaf-updater-journal.json").exists())
        status = json.loads((local / "target" / "dev-launcher" / "update-status.json").read_text(encoding="utf-8"))
        self.assertEqual(status["stage"], "preflight")

        # Subcase B: branch/commit change during _snapshot_untracked
        def race_commit(path: Path):
            snap = orig_snapshot_untracked(path)
            (path / "race_commit.txt").write_text("committed_during_snapshot\n", encoding="utf-8")
            run_git(path, "add", "race_commit.txt")
            run_git(path, "commit", "-m", "race commit")
            return snap

        try:
            os.environ["PATH"] = f"{bin_dir}:{old_path}"
            with mock.patch.object(update_mod, "_snapshot_untracked", side_effect=race_commit):
                rc2 = update_mod.run_update("main", local, upstream_url=str(bare))
        finally:
            os.environ["PATH"] = old_path

        race_head = run_git(local, "rev-parse", "HEAD").stdout.decode().strip()
        self.assertNotEqual(rc2, 0)
        self.assertNotEqual(race_head, base_sha)
        self.assertFalse((local / ".git" / "loaf-updater-journal.json").exists())
        status2 = json.loads((local / "target" / "dev-launcher" / "update-status.json").read_text(encoding="utf-8"))
        self.assertEqual(status2["stage"], "preflight")
        self.assert_old_binary_intact(local)

    def test_cleanup_does_not_prune_unrelated_stale_worktrees(self) -> None:
        """F2: owned-only cleanup never runs global git worktree prune."""
        bare, local, base_sha, up_sha = self.setup_upstream_and_local("wt-prune", "v1.1.0", "v1.1.0")
        bin_dir = self.tmp / "bin-wtp"
        create_fake_cargo(bin_dir)

        # Create an unrelated worktree and delete its directory manually so it is stale/prunable
        stale_wt = self.tmp / "unrelated-stale-wt"
        run_git(local, "worktree", "add", "--detach", str(stale_wt), base_sha)
        shutil.rmtree(stale_wt)
        stale_admin = local / ".git" / "worktrees" / "unrelated-stale-wt"
        self.assertTrue(stale_admin.is_dir())

        proc = self.run_updater_cli(local, "main", bare, bin_dir)
        self.assertEqual(proc.returncode, 0, f"stdout={proc.stdout}\nstderr={proc.stderr}")
        self.assertEqual(run_git(local, "rev-parse", "HEAD").stdout.decode().strip(), up_sha)

        # Unrelated stale worktree metadata must remain untouched while owned candidate worktree is removed
        self.assertTrue(stale_admin.is_dir(), "Unrelated stale worktree registration was pruned!")
        remaining_admins = [p.name for p in (local / ".git" / "worktrees").iterdir()]
        self.assertEqual(remaining_admins, ["unrelated-stale-wt"])

    def test_production_cli_ignores_hostile_env_overrides(self) -> None:
        """F3: canonical production CLI ignores LOAF_UPDATE_UPSTREAM_URL and LOAF_UPDATE_RELEASE_API_URL."""
        bare, local, base_sha, _ = self.setup_upstream_and_local("hostile-env", "v1.1.0", "v1.1.0")
        bin_dir = self.tmp / "bin-hostile"
        create_fake_cargo(bin_dir)

        real_git = shutil.which("git")
        assert real_git is not None
        spy_log = self.tmp / "fetch-spy.log"
        spy_dir = self.tmp / "spy-git"
        spy_dir.mkdir()
        git_spy = spy_dir / "git"
        git_spy.write_text(
            f"""#!/usr/bin/env python3
import os, sys
args = sys.argv[1:]
if "fetch" in args:
    with open({repr(str(spy_log))}, "a", encoding="utf-8") as f:
        f.write(" ".join(args) + "\\n")
    sys.stderr.write("blocked test network fetch\\n")
    sys.exit(1)
os.execv({repr(real_git)}, ["git", *args])
""",
            encoding="utf-8",
        )
        git_spy.chmod(0o755)

        evil_api = self.write_release_api_file("v1.1.0")
        env = os.environ.copy()
        env["PATH"] = f"{spy_dir}:{bin_dir}:{env['PATH']}"
        env["LOAF_UPDATE_UPSTREAM_URL"] = str(bare)
        env["LOAF_UPDATE_RELEASE_API_URL"] = evil_api
        env["HTTPS_PROXY"] = "http://127.0.0.1:1"
        env["https_proxy"] = "http://127.0.0.1:1"

        proc_main = subprocess.run(
            [sys.executable, str(UPDATE_SCRIPT), "--channel", "main", "--source-root", str(local)],
            env=env,
            capture_output=True,
            text=True,
            timeout=20,
        )
        self.assertNotEqual(proc_main.returncode, 0)
        fetch_calls = spy_log.read_text(encoding="utf-8")
        self.assertIn("https://github.com/m-uvex/loaf-fm.git", fetch_calls)
        self.assertNotIn(str(bare), fetch_calls)
        self.assertEqual(run_git(local, "rev-parse", "HEAD").stdout.decode().strip(), base_sha)

        proc_rel = subprocess.run(
            [sys.executable, str(UPDATE_SCRIPT), "--channel", "release", "--source-root", str(local)],
            env=env,
            capture_output=True,
            text=True,
            timeout=20,
        )
        self.assertNotEqual(proc_rel.returncode, 0)
        status_rel = json.loads((local / "target" / "dev-launcher" / "update-status.json").read_text(encoding="utf-8"))
        self.assertEqual(status_rel["stage"], "fetch")
        self.assertEqual(run_git(local, "rev-parse", "HEAD").stdout.decode().strip(), base_sha)

    def test_missing_git_identity_rejected_cleanly_without_dummy_author(self) -> None:
        """F4: honor native Git identity; never synthesize dummy author when identity is missing."""
        bare, local, base_sha, up_sha = self.setup_upstream_and_local("no-ident", "v1.1.0", "v1.1.0")
        run_git(local, "config", "--unset", "user.name")
        run_git(local, "config", "--unset", "user.email")

        bin_dir = self.tmp / "bin-noid"
        create_fake_cargo(bin_dir)
        empty_home = self.tmp / "empty-home"
        empty_home.mkdir()

        clean_env = {
            "PATH": f"{bin_dir}:{os.environ['PATH']}",
            "HOME": str(empty_home),
            "XDG_CONFIG_HOME": str(empty_home),
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_CONFIG_GLOBAL": "/dev/null",
        }

        # Case A: dirty checkout requiring stash/commit must fail clearly at preflight without dummy author
        (local / "tool.sh").write_text("#!/bin/sh\necho dirty_needs_ident\n", encoding="utf-8")
        fixture_updater = self.create_fixture_updater_script(bare)
        proc_fail = subprocess.run(
            [sys.executable, str(fixture_updater), "--channel", "main", "--source-root", str(local)],
            env=clean_env,
            capture_output=True,
            text=True,
            timeout=30,
        )
        self.assertNotEqual(proc_fail.returncode, 0)
        self.assertEqual(run_git(local, "rev-parse", "HEAD").stdout.decode().strip(), base_sha)
        self.assertEqual(run_git(local, "stash", "list").stdout.decode().strip(), "")
        self.assert_old_binary_intact(local)
        status = json.loads((local / "target" / "dev-launcher" / "update-status.json").read_text(encoding="utf-8"))
        self.assertEqual(status["stage"], "preflight")
        self.assertIn("user.name", status["message"])

        # Case B: dirty checkout succeeds when native Git environment identity is supplied
        env_ident = clean_env.copy()
        env_ident["GIT_AUTHOR_NAME"] = "Native Env User"
        env_ident["GIT_AUTHOR_EMAIL"] = "native@example.invalid"
        env_ident["GIT_COMMITTER_NAME"] = "Native Env User"
        env_ident["GIT_COMMITTER_EMAIL"] = "native@example.invalid"
        proc_env = subprocess.run(
            [sys.executable, str(fixture_updater), "--channel", "main", "--source-root", str(local)],
            env=env_ident,
            capture_output=True,
            text=True,
            timeout=30,
        )
        self.assertEqual(proc_env.returncode, 0, f"stdout={proc_env.stdout}\nstderr={proc_env.stderr}")
        self.assertEqual(run_git(local, "rev-parse", "HEAD").stdout.decode().strip(), up_sha)

        # Case C: clean fast-forward update succeeds without configured identity
        bare2, local2, _, up_sha2 = self.setup_upstream_and_local("no-ident-clean", "v1.1.0", "v1.1.0")
        run_git(local2, "config", "--unset", "user.name")
        run_git(local2, "config", "--unset", "user.email")
        fixture_updater2 = self.create_fixture_updater_script(bare2)
        proc_clean = subprocess.run(
            [sys.executable, str(fixture_updater2), "--channel", "main", "--source-root", str(local2)],
            env=clean_env,
            capture_output=True,
            text=True,
            timeout=30,
        )
        self.assertEqual(proc_clean.returncode, 0, f"stdout={proc_clean.stdout}\nstderr={proc_clean.stderr}")
        self.assertEqual(run_git(local2, "rev-parse", "HEAD").stdout.decode().strip(), up_sha2)

    def test_publish_failure_recovery_message_is_phase_aware_and_records_source_root(self) -> None:
        """F5: post-restore failure never directs blind stash apply and records source_root."""
        bare, local, _, _ = self.setup_upstream_and_local("pub-recover", "v1.1.0", "v1.1.0")
        bin_dir = self.tmp / "bin-pr"
        create_fake_cargo(bin_dir)
        (local / "tool.sh").write_text("#!/bin/sh\necho restored_dirty_edit\n", encoding="utf-8")

        update_mod = load_update_loaf()
        old_path = os.environ["PATH"]
        try:
            os.environ["PATH"] = f"{bin_dir}:{old_path}"
            rc = update_mod.run_update(
                "main",
                local,
                upstream_url=str(bare),
                publish_fn=mock.Mock(side_effect=OSError("Simulated disk full")),
            )
        finally:
            os.environ["PATH"] = old_path

        self.assertNotEqual(rc, 0)
        self.assert_old_binary_intact(local)

        journal = json.loads((local / ".git" / "loaf-updater-journal.json").read_text(encoding="utf-8"))
        self.assertEqual(journal["recovery_stage"], "publish_failed")
        self.assertEqual(journal["source_root"], str(local.resolve()))

        # Retry hits recovery_required with phase-aware conservative message
        proc2 = self.run_updater_cli(local, "main", bare, bin_dir)
        self.assertNotEqual(proc2.returncode, 0)
        status2 = json.loads((local / "target" / "dev-launcher" / "update-status.json").read_text(encoding="utf-8"))
        self.assertEqual(status2["stage"], "recovery_required")
        self.assertEqual(status2["backup"]["source_root"], str(local.resolve()))
        msg = status2["message"]
        self.assertIn(str(local.resolve()), msg)
        self.assertIn(journal["stash_oid"], msg)
        self.assertIn("already", msg.lower())
        self.assertNotIn("git stash apply --index", msg)

    def test_unexpected_exception_before_integration_cleans_candidate_and_ref(self) -> None:
        """R2: early unexpected exception cleans owned candidate worktree/ref without running global prune."""
        bare, local, _, _ = self.setup_upstream_and_local("unexpected-early", "v1.1.0", "v1.1.0")
        bin_dir = self.tmp / "bin-ue"
        create_fake_cargo(bin_dir)

        # Unrelated stale worktree must be preserved
        unrelated_dir = self.tmp / "unrelated-wt"
        run_git(local, "worktree", "add", str(unrelated_dir), "HEAD")
        shutil.rmtree(unrelated_dir)

        update_mod = load_update_loaf()
        old_path = os.environ["PATH"]
        with mock.patch.object(update_mod, "_compute_source_fingerprint", side_effect=RuntimeError("Simulated early crash/timeout")):
            try:
                os.environ["PATH"] = f"{bin_dir}:{old_path}"
                rc = update_mod.run_update("main", local, upstream_url=str(bare))
            finally:
                os.environ["PATH"] = old_path

        self.assertNotEqual(rc, 0)
        status = json.loads((local / "target" / "dev-launcher" / "update-status.json").read_text(encoding="utf-8"))
        self.assertEqual(status["state"], "failed")
        self.assertEqual(status["stage"], "error")

        # Owned candidate worktree and ref must be cleaned
        wt_list = run_git(local, "worktree", "list", "--porcelain").stdout.decode()
        self.assertNotIn("cand-", wt_list)
        refs = run_git(local, "for-each-ref", "refs/loaf-update/").stdout.decode()
        self.assertEqual(refs.strip(), "")

        # Unrelated prunable worktree must NOT have been pruned
        self.assertIn("unrelated-wt", wt_list)

    def test_clean_source_publish_failure_journal_and_recovery_message(self) -> None:
        """R3: clean-source integration failure does not store stash marker or mention backup stash."""
        bare, local, _, _ = self.setup_upstream_and_local("clean-pub-fail", "v1.1.0", "v1.1.0")
        bin_dir = self.tmp / "bin-cpf"
        create_fake_cargo(bin_dir)

        update_mod = load_update_loaf()
        old_path = os.environ["PATH"]
        try:
            os.environ["PATH"] = f"{bin_dir}:{old_path}"
            rc = update_mod.run_update(
                "main",
                local,
                upstream_url=str(bare),
                publish_fn=mock.Mock(side_effect=OSError("Simulated disk full")),
            )
        finally:
            os.environ["PATH"] = old_path

        self.assertNotEqual(rc, 0)
        journal_path = local / ".git" / "loaf-updater-journal.json"
        self.assertTrue(journal_path.exists())
        journal = json.loads(journal_path.read_text(encoding="utf-8"))
        self.assertIsNone(journal.get("stash_marker"))
        self.assertIsNone(journal.get("stash_oid"))

        rec_msg = update_mod._format_recovery_message(journal, journal_path)
        self.assertNotIn("stash", rec_msg.lower())
        self.assertIn("fast-forwarded", rec_msg)


if __name__ == "__main__":
    unittest.main()
