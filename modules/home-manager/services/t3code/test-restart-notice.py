"""Check the restart notice hook against fixture transcripts and t3-update's restart log.

Usage: test-restart-notice.py RESTART_NOTICE
"""

import json
import os
from datetime import datetime, timedelta, timezone
from pathlib import Path
import subprocess
import sys
import tempfile

restart_notice = sys.argv[1]
cases = 0

with tempfile.TemporaryDirectory() as directory:
    root = Path(directory)

    # Restart notice: restarts after the session's first entry are reported once per session.
    now = datetime.now(timezone.utc)
    transcript = root / "transcript.jsonl"
    log = root / "restarts.log"
    cgroup = root / "cgroup"
    notified = root / "notified"
    counter = [0]

    def notice(entries, restarts, source="resume", unit="t3code.service",
               restarted="t3code.service t3code-bn.service", session=None):
        global cases
        cases += 1
        counter[0] += 1
        session = session or f"session-{counter[0]}"
        # Transcripts also hold metadata records without timestamps.
        transcript.write_text(
            json.dumps({"type": "file-history-snapshot", "messageId": "m1"}) + "\n"
            + "".join(json.dumps({"type": "assistant", "timestamp": stamp}) + "\n" for stamp in entries)
        )
        log.write_text("".join(f"{stamp}\tt3-update\t{restarted}\tT3 a -> b\n" for stamp in restarts))
        cgroup.write_text(f"0::/user.slice/user-1000.slice/user@1000.service/app.slice/{unit}\n")
        payload = json.dumps({"source": source, "transcript_path": str(transcript), "session_id": session})
        env = {**os.environ, "T3CODE_RESTART_LOG": str(log), "T3CODE_CGROUP_FILE": str(cgroup),
               "T3CODE_NOTICE_STATE": str(notified)}
        result = subprocess.run([restart_notice], env=env, input=payload, capture_output=True, text=True)
        assert result.returncode == 0, (result.returncode, result.stderr)
        return result.stdout

    def iso(delta):
        return (now - delta).isoformat()

    after = notice([iso(timedelta(hours=2))], [iso(timedelta(hours=1))], session="s-after")
    assert "t3code.service, the server behind this session, restarted" in after, after
    assert "restarted by t3-update (T3 a -> b)" in after, after
    # Reported once; a later restart is reported on the next resume.
    assert notice([iso(timedelta(hours=2))], [iso(timedelta(hours=1))], session="s-after") == ""
    again = notice([iso(timedelta(hours=2))], [iso(timedelta(hours=1)), iso(timedelta(minutes=10))], session="s-after")
    assert again.count("restarted by") == 1 and iso(timedelta(minutes=10)) in again, again
    bn = notice([iso(timedelta(hours=2))], [iso(timedelta(hours=1))], unit="t3code-bn.service")
    assert "t3code-bn.service, the server behind this session" in bn, bn
    # Sessions outside a T3 unit, or under a unit that did not restart, get nothing.
    assert notice([iso(timedelta(hours=2))], [iso(timedelta(hours=1))], unit="tmux.service") == ""
    assert notice([iso(timedelta(hours=2))], [iso(timedelta(hours=1))], unit="t3code-bn.service", restarted="t3code.service") == ""
    # A session that started after the restart was not interrupted by it.
    assert notice([iso(timedelta(hours=1))], [iso(timedelta(hours=2))]) == ""
    # A turn cut off mid-stream wrote entries up to the kill; the record,
    # written after the restart, is still reported. So is a very young session.
    cut = notice([iso(timedelta(hours=2)), iso(timedelta(minutes=59, seconds=59))], [iso(timedelta(hours=1))])
    assert "restarted" in cut, cut
    young = notice([iso(timedelta(seconds=14))], [iso(timedelta(seconds=3))])
    assert "restarted" in young, young
    assert notice([iso(timedelta(hours=2))], [iso(timedelta(hours=1))], source="clear") == ""
    assert notice([iso(timedelta(days=10))], [iso(timedelta(days=9))]) == ""
print(f"T3 restart notice: {cases} cases passed")
