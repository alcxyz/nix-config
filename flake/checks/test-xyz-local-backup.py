"""Run xyz-local-backup against simulated zfs and syncoid commands.

The simulated destroy checks the safety rules itself, so they hold in every case:
only the job's own snapshots go, never this run's, and only once this run has
copied every app's dataset and the one that the snapshot belongs to. The simulated syncoid refuses to delete a copy or to write to
an unencrypted one.
"""

import datetime as dt
import json
import os
import random
import re
import subprocess
import sys
import tempfile
import unittest
import uuid
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

# The latest copy only, the history of 7 days, 4 weeks and 3 months, and one day.
LATEST_SCRIPT, HISTORY_SCRIPT, ONE_DAY_SCRIPT = (Path(path).read_text() for path in sys.argv[1:4])

APPS = ("calibre", "calibre-web", "plex", "qbittorrent", "stash")
SOURCES = [f"fixture-appstate/{app}" for app in APPS]
COPIES = [f"fixture-backup/appstate/{app}" for app in APPS]
OWN = re.compile(r"syncoid_appstate-history-[0-9a-f-]{36}_xyz_(?=\d{4}-)")
OLD = re.compile(r"syncoid_xyz_(?=\d{4}-)")
RETENTION = (("%Y-%m-%d", 7), ("%G-%V", 4), ("%Y-%m", 3))
START = dt.datetime(2026, 1, 1, 5, 20, tzinfo=dt.timezone.utc)

# A snapshot is {"created": clock, "txg": order on its pool, "guid": identity}.
FAKE = r'''#!@python@ -IS
import datetime, json, os, re, sys
path = os.environ["FAKE_STATE"]
state = json.load(open(path))
snaps = state["snaps"]
fault = state["fault"]
args = sys.argv[1:]
name = os.path.basename(sys.argv[0])

def save():
    json.dump(state, open(path, "w"))

def fail(message):
    print(message, file=sys.stderr)
    sys.exit(2)

state["calls"] += 1
state["log"].append(" ".join([name, *args[:1]]))
save()
broken = state["fail_call"] == state["calls"] and state["fail_mode"]
if broken == "exit":
    fail(f"injected failure of {name} {args}")

def show(rows):
    # A partial listing without its first or last row or without any, which zfs reports
    # on stderr. The job shouldn't lose anything even if it doesn't.
    if broken:
        rows = rows[1:] if "first" in broken else rows[:-1] if "last" in broken else []
        if "reported" in broken:
            print("cannot iterate filesystems: I/O error", file=sys.stderr)
    for row in rows:
        print(row)

def sync(source, target):
    if fault == ["skip", source]:
        return
    identifier = "".join(a.split("=")[1] + "_" for a in args if a.startswith("--identifier="))
    prefix = f"syncoid_{identifier}xyz"
    stamp = datetime.datetime.fromtimestamp(state["now"], datetime.timezone.utc).strftime(
        prefix + "_%Y-%m-%d:%H:%M:%S-GMT00:00")
    if stamp in snaps[source]:
        fail("snapshot exists")
    state["count"] += 1
    snaps[source][stamp] = {"created": state["now"], "txg": state["count"], "guid": state["count"]}
    state["made"].append(state["count"])
    save()
    if fault == ["fail", source]:
        fail("sync failed")
    # A missing copy starts from the oldest snapshot.
    if target not in snaps:
        snaps[target] = {}
        for snap, value in sorted(snaps[source].items(), key=lambda row: row[1]["txg"])[:1]:
            state["count"] += 1
            snaps[target][snap] = dict(value, txg=state["count"])
    # Syncoid starts from the shared snapshot with the latest creation time. ZFS
    # skips what the copy already has. Otherwise the copy may not have moved on,
    # except for snapshots without changes, unless a rollback removes them.
    shared = [s for s in snaps[target] if s in snaps[source]]
    if not shared:
        fail("copy has no matching snapshots")
    last = max(shared, key=lambda s: snaps[target][s]["created"])
    for snap, value in sorted(snaps[source].items(), key=lambda row: row[1]["txg"]):
        if value["txg"] <= snaps[source][last]["txg"]:
            continue
        if snap not in snaps[target]:
            later = [s for s, v in snaps[target].items() if v["txg"] > snaps[target][last]["txg"]]
            if "--no-rollback" not in args:
                for extra in later:
                    del snaps[target][extra]
            elif not all(snaps[target][s].get("unchanged") for s in later):
                fail("copy has moved on")
            state["count"] += 1
            snaps[target][snap] = dict(value, txg=state["count"])
        last = snap
    if "--keep-sync-snap" not in args:
        for dataset in (source, target):
            for snap in [s for s in snaps[dataset] if s.startswith(prefix) and s != stamp]:
                del snaps[dataset][snap]
    state["copied"][target] = snaps[target]
    save()

if name == "id":
    print(0)
elif name == "uname":
    print("xyz")
elif name == "zpool":
    pass
elif name == "syncoid":
    root, copy = args[-2:]
    if "--force-delete" in args:
        state["violations"].append(f"syncoid may delete {copy}")
        save()
    assert "--recursive" in args
    for source in [n for n in list(snaps) if n == root or n.startswith(root + "/")]:
        target = copy + source.removeprefix(root)
        if target in state["unencrypted"]:
            state["violations"].append(f"syncoid wrote to unencrypted {target}")
            save()
        sync(source, target)
elif args[0] == "destroy":
    dataset, snap = args[1].split("@")
    guids = {d: {v["guid"] for v in s.values()} for d, s in snaps.items()}
    copied = all(guids[s] & guids[c] & set(state["made"]) for s, c in state["pairs"])
    if len(args) != 2 or not re.match(state["own"], snap):
        state["violations"].append(f"destroyed {args[1:]}")
    if snaps[dataset][snap]["guid"] in state["made"]:
        state["violations"].append(f"destroyed this run's {args[1]}")
    if not copied:
        state["violations"].append(f"destroyed {args[1]} before every dataset was copied")
    source = next(dataset.replace(c, s, 1) for s, c in state["pairs"]
                  if f"{dataset}/".startswith((f"{s}/", f"{c}/")))
    copy = next(source.replace(s, c, 1) for s, c in state["pairs"] if f"{source}/".startswith(f"{s}/"))
    if not guids[source] & guids[copy] & set(state["made"]):
        state["violations"].append(f"destroyed {args[1]}, which this run did not copy")
    if fault[0] == "destroy":
        save()
        fail("destroy failed")
    del snaps[dataset][snap]
    state["destroyed"].append(args[1])
    save()
elif args[0] == "get":
    field, item = args[-2:]
    if field == "guid":
        dataset, snap = item.split("@")
        if fault == ["guid", dataset]:
            fail("cannot read guid")
        print(-1 if fault == ["mismatch", dataset] else snaps[dataset][snap]["guid"])
    else:
        fail(f"unexpected get {args}")
elif args[0] == "list" and "snapshot" in args:
    dataset = args[-1]
    if fault == ["list", dataset] and "name,creation" in args:
        fail("cannot list")
    key = {"creation": "created", "createtxg": "txg"}[args[args.index("-S") + 1]] if "-S" in args else "txg"
    show([f"{dataset}@{snap}\t{value['created']}"
          for snap, value in sorted(snaps[dataset].items(), key=lambda row: -row[1][key])])
elif args[0] == "list":
    names = [n for n in ["fixture-backup", *state["parents"], *snaps]
             if n == args[-1] or n.startswith(args[-1] + "/") and "-r" in args and "0" not in args]
    if not names:
        fail(f"cannot open {args[-1]}")
    rows = []
    for n in names:
        columns = {"name": n, "encryption": "off" if n in state["unencrypted"] else "aes-256-gcm",
                   "keystatus": "-" if n in state["unencrypted"] else "available"}
        rows.append("\t".join(columns[c] for c in args[args.index("-o") + 1].split(",")))
    show(rows)
elif args[:2] == ["create", "-p"]:
    state["parents"].append(args[-1])
    save()
else:
    fail(f"unexpected {name} {args}")
'''


def expected_history(snaps):
    """The retention policy, written independently of the script."""
    kept = set()
    order = sorted(snaps, key=lambda snap: -snaps[snap]["txg"])
    for pattern, count in RETENTION:
        newest = {}
        for snap in order:
            when = dt.datetime.fromtimestamp(snaps[snap]["created"], dt.timezone.utc)
            newest.setdefault(when.strftime(pattern), snap)
        kept.update(list(newest.values())[:count])
    return kept


class LocalBackup(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        root = Path(self.temp.name)
        self.bin = root / "bin"
        self.bin.mkdir()
        for name in ("id", "uname", "zpool", "zfs", "syncoid"):
            tool = self.bin / name
            tool.write_text(FAKE.replace("@python@", sys.executable))
            tool.chmod(0o755)
        self.state_path = root / "state.json"
        self.state = {
            "now": 0, "count": 1, "own": OWN.pattern, "pairs": list(zip(SOURCES, COPIES)),
            "unencrypted": [], "parents": ["fixture-backup/appstate"],
            "calls": 0, "log": [], "fail_call": 0, "fail_mode": None, "copied": {}, "made": [], "destroyed": [], "violations": [], "fault": [None],
            "snaps": {dataset: {} for dataset in SOURCES + COPIES},
        }
        self.add_everywhere("migration-final", START - dt.timedelta(days=30))

    def add_everywhere(self, name, when):
        for dataset in SOURCES + COPIES:
            self.state["snaps"][dataset][name] = {"created": int(when.timestamp()), "txg": 1, "guid": 1}

    def run_backup(self, script, when, fault=(None,), check=True, fail_call=0, fail_mode="exit"):
        script = re.sub(r"^export PATH=.*$", f'export PATH="{self.bin}:$PATH"', script, flags=re.M)
        script = script.replace("/run/lock", f"{self.temp.name}/lock")
        self.state.update(now=int(when.timestamp()), made=[], destroyed=[], copied={}, calls=0, log=[],
                          fault=list(fault), fail_call=fail_call, fail_mode=fail_mode)
        self.state_path.write_text(json.dumps(self.state))
        env = dict(os.environ, FAKE_STATE=str(self.state_path), TZ="UTC",
                   PATH=f"{self.bin}:{os.environ['PATH']}")
        result = subprocess.run(["bash", "-c", script, "xyz-local-backup", "appstate"],
                                env=env, capture_output=True, text=True, check=False)
        self.state = json.loads(self.state_path.read_text())
        self.assertEqual(self.state["violations"], [])
        if check:
            self.assertEqual(result.returncode, 0, result.stderr)
        return result

    def own(self, dataset, prefix=OWN):
        return {snap: value for snap, value in self.state["snaps"][dataset].items() if prefix.match(snap)}

    def days(self, dataset, prefix=OWN):
        return sorted(prefix.sub("", snap)[:10] for snap in self.own(dataset, prefix))

    def test_latest_only_without_retention(self):
        for day in range(3):
            self.run_backup(LATEST_SCRIPT, START + dt.timedelta(days=day))
        for dataset in SOURCES + COPIES:
            self.assertEqual(self.days(dataset, OLD), ["2026-01-03"])

    def test_switch_from_latest_only(self):
        self.run_backup(LATEST_SCRIPT, START)
        for day in (1, 2):
            self.run_backup(HISTORY_SCRIPT, START + dt.timedelta(days=day))
        for source, copy in zip(SOURCES, COPIES):
            self.assertEqual(self.days(source), ["2026-01-03"])
            self.assertEqual(self.days(copy), ["2026-01-02", "2026-01-03"])
            # The old mode's last snapshot isn't the history's to remove.
            self.assertEqual(self.days(copy, OLD), ["2026-01-01"])

    def test_history(self):
        # Four weeks that were copied but never pruned, then two weeks of runs:
        # 28 February to 10 April, so that the copies span three months.
        for day in range(58, 86):
            when = START + dt.timedelta(days=day)
            self.state["count"] += 1
            snap = {"created": int(when.timestamp()), "txg": self.state["count"], "guid": self.state["count"]}
            name = when.strftime(f"syncoid_appstate-history-{uuid.uuid4()}_xyz_%Y-%m-%d:%H:%M:%S-GMT00:00")
            for dataset in SOURCES + COPIES:
                self.state["snaps"][dataset][name] = snap
        for day in range(86, 100):
            self.run_backup(HISTORY_SCRIPT, START + dt.timedelta(days=day))
        expected = ["2026-02-28", "2026-03-22", "2026-03-29", "2026-03-31"]
        expected += [f"2026-04-{day:02}" for day in range(4, 11)]
        for source, copy in zip(SOURCES, COPIES):
            self.assertEqual(self.days(copy), expected)
            self.assertEqual(self.days(source), ["2026-04-10"])
            for dataset in (source, copy):
                self.assertIn("migration-final", self.state["snaps"][dataset])

    def test_snapshot_made_on_the_copy_is_kept(self):
        self.run_backup(HISTORY_SCRIPT, START)
        self.state["count"] += 1
        self.state["snaps"][COPIES[0]]["manual"] = {
            "created": self.state["now"], "txg": self.state["count"], "guid": self.state["count"], "unchanged": True}
        self.run_backup(HISTORY_SCRIPT, START + dt.timedelta(days=1))
        self.assertIn("manual", self.state["snaps"][COPIES[0]])

    def test_missed_days_keep_older_copies(self):
        for day in (0, 1, 2, 40):
            self.run_backup(HISTORY_SCRIPT, START + dt.timedelta(days=day))
        self.assertEqual(self.days(COPIES[2]), ["2026-01-01", "2026-01-02", "2026-01-03", "2026-02-10"])

    def test_other_jobs_snapshots_are_kept(self):
        stamp = "2025-12-12:05:20:00-GMT00:00"
        others = [f"syncoid_{job}_{stamp}" for job in (
            "xyz", "nex", "xyz_nex", "offsite_xyz", "appstate-history_xyz", f"appstate-history-{uuid.uuid4()}_nex",
            f"appstate-history-{uuid.uuid4()}_xyz_nex")]
        for name in others:
            self.add_everywhere(name, START - dt.timedelta(days=20))
        for day in range(9):
            self.run_backup(HISTORY_SCRIPT, START + dt.timedelta(days=day))
        self.assertTrue(self.state["destroyed"])
        for snaps in self.state["snaps"].values():
            self.assertLessEqual(set(others), snaps.keys())

    def check_faults_and_clock_jumps(self, seed):
        """Whatever fails and wherever the clock goes, a run that succeeds has
        copied everything and kept what the policy says, and one that fails before
        pruning has lost nothing (the simulated destroy checks the rest)."""
        rng = random.Random(seed)
        when = START
        pruned = succeeded = 0
        for number in range(26):
            when += dt.timedelta(days=rng.choice([1, 1, 1, 1, 6, 25, -3, -40]), seconds=rng.randrange(600))
            when = max(when, START + dt.timedelta(seconds=number))
            fault = (None,)
            # Enough clean runs in between to build up something to prune.
            if number % 3 == 2:
                index = rng.randrange(len(APPS))
                kind = rng.choice(["skip", "fail", "guid", "mismatch", "list", "destroy"])
                fault = (kind, rng.choice([SOURCES, COPIES])[index]
                         if kind in ("guid", "mismatch", "list") else SOURCES[index])
            if number % 5 == 1:
                self.state["count"] += 1
                self.state["snaps"][rng.choice(SOURCES)][f"manual-{number}"] = {
                    "created": int(when.timestamp()) - 1, "txg": self.state["count"], "guid": self.state["count"]}
            before = {copy: set(self.state["snaps"][copy]) for copy in COPIES}
            with self.subTest(seed=seed, run=number, fault=fault):
                result = self.run_backup(HISTORY_SCRIPT, when, fault, check=False)
                destroyed = self.state["destroyed"]
                for copy in COPIES:
                    self.assertEqual(before[copy] - set(self.state["snaps"][copy]),
                                     {name.split("@")[1] for name in destroyed
                                      if name.startswith(f"{copy}@")} & before[copy])
                if result.returncode:
                    # Only a fault may stop a run, never the clock.
                    self.assertNotEqual(fault, (None,), result.stderr)
                    if fault[0] not in ("list", "destroy"):
                        self.assertEqual(destroyed, [])
                    continue
                self.assertIn(fault[0], (None, "destroy"))
                succeeded += 1
                pruned += len(destroyed)
                for source, copy in zip(SOURCES, COPIES):
                    (made,) = self.own(source).values()
                    self.assertIn(made["guid"], self.state["made"])
                    history = self.own(copy)
                    self.assertIn(made["guid"], [value["guid"] for value in history.values()])
                    copied = {name: value for name, value in self.state["copied"][copy].items()
                              if OWN.match(name)}
                    self.assertEqual(expected_history(copied), set(history))
        self.assertGreaterEqual(succeeded, 17)
        self.assertGreater(pruned, 50)

    def test_faults_and_clock_jumps_1(self):
        self.check_faults_and_clock_jumps(1)

    def test_faults_and_clock_jumps_2(self):
        self.check_faults_and_clock_jumps(2)

    def test_faults_and_clock_jumps_3(self):
        self.check_faults_and_clock_jumps(3)

    def test_fresh_copy_survives_a_clock_set_back(self):
        self.run_backup(HISTORY_SCRIPT, START + dt.timedelta(days=20))
        for day in range(9):
            self.run_backup(HISTORY_SCRIPT, START + dt.timedelta(days=day))
            fresh = (START + dt.timedelta(days=day)).date().isoformat()
            for source, copy in zip(SOURCES, COPIES):
                self.assertEqual(self.days(source), [fresh])
                self.assertIn(fresh, self.days(copy))


    def check_every_failure(self, situation, share):
        """Break each command that a run makes in turn: it fails, or it prints only a
        part of a listing. The run must then fail as well, and the simulated
        commands check that it did no harm. Even a partial listing that nothing
        reports may only lead to removing less. Each day the previous copy is due
        to go."""
        fault = {"skipped": ("skip", SOURCES[-1]), "nested": ("skip", f"{SOURCES[0]}/nested")}.get(situation, (None,))
        if situation == "nested":
            for dataset in (SOURCES[0], COPIES[0]):
                self.state["snaps"][f"{dataset}/nested"] = dict(self.state["snaps"][dataset])
        for day in range(2):
            self.run_backup(ONE_DAY_SCRIPT, START + dt.timedelta(days=day))
        if situation == "unencrypted":
            self.state["unencrypted"] = [COPIES[-1]]
        elif situation == "missing":
            self.state["parents"] = []
            for copy in COPIES:
                del self.state["snaps"][copy]
        start = json.dumps(self.state)
        when = START + dt.timedelta(days=2)
        result = self.run_backup(ONE_DAY_SCRIPT, when, fault, check=False)
        self.assertEqual(result.returncode == 0, situation in ("clean", "missing"), result.stderr)
        log = self.state["log"]
        self.assertGreater(len(log), 15)
        breaks = [(call, mode) for call, name in enumerate(log, 1)
                  for mode in ("exit", "reported first", "reported all", "silent first", "silent last", "silent all")
                  if mode == "exit" or name == "zfs list" and not (
                      # Only ZFS can tell that a dataset is missing from a listing.
                      mode.startswith("silent") and situation == "unencrypted")]
        for call, mode in breaks[share::4]:
            with self.subTest(situation=situation, call=call, name=log[call - 1], mode=mode):
                self.state = json.loads(start)
                result = self.run_backup(ONE_DAY_SCRIPT, when, fault, check=False, fail_call=call, fail_mode=mode)
                if not mode.startswith("silent"):
                    self.assertNotEqual(result.returncode, 0)
                if situation in ("skipped", "unencrypted"):
                    self.assertNotEqual(result.returncode, 0)
                    self.assertEqual(self.state["destroyed"], [])
                elif result.returncode == 0:
                    if situation == "nested":
                        # Missed in the listing, so left alone.
                        for dataset in (SOURCES[0], COPIES[0]):
                            self.assertEqual(self.days(f"{dataset}/nested"), ["2026-01-02"])
                    for source, copy in zip(SOURCES, COPIES):
                        self.assertIn("2026-01-03", self.days(source))
                        self.assertIn("2026-01-03", self.days(copy))

    def test_missing_copy_is_created(self):
        for copy in COPIES:
            del self.state["snaps"][copy]
        for day, script in enumerate((LATEST_SCRIPT, HISTORY_SCRIPT, HISTORY_SCRIPT)):
            self.run_backup(script, START + dt.timedelta(days=day))
            for copy in COPIES:
                self.assertIn("migration-final", self.state["snaps"][copy])

    def test_unencrypted_copy_or_child_is_refused(self):
        self.run_backup(HISTORY_SCRIPT, START)
        for name in (COPIES[0], f"{COPIES[0]}/child"):
            self.state["snaps"].setdefault(name, {})
            self.state["unencrypted"] = [name]
            for script in (LATEST_SCRIPT, HISTORY_SCRIPT):
                result = self.run_backup(script, START + dt.timedelta(days=1), check=False)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("is not encrypted", result.stderr)
                self.assertEqual(self.state["made"], [])

    def test_unknown_copy_is_never_replaced(self):
        for script in (LATEST_SCRIPT, HISTORY_SCRIPT):
            self.state["snaps"][COPIES[0]] = {}
            result = self.run_backup(script, START, check=False)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(self.state["snaps"][COPIES[0]], {})


for _share in range(4):
    for _situation in ("clean", "skipped", "nested", "unencrypted", "missing"):
        setattr(LocalBackup, f"test_every_failure_{_situation}_{_share}",
                lambda self, situation=_situation, share=_share: self.check_every_failure(situation, share))


def run_case(case):
    result = unittest.TextTestRunner(stream=sys.stdout, verbosity=2).run(unittest.TestSuite([case]))
    return result.wasSuccessful()


if __name__ == "__main__":
    # Each case has its own state and mostly waits for processes, so run them together.
    cases = list(unittest.defaultTestLoader.loadTestsFromTestCase(LocalBackup))
    with ThreadPoolExecutor(12) as pool:
        passed = list(pool.map(run_case, cases))
    sys.exit(0 if passed and all(passed) else 1)
