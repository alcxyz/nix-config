"""Check that T3 starts with the session variables.

Usage: test-session-env.py WRAPPER SESSION_VARS NAME...

The wrapper runs with an empty environment, as under a user manager that
started before the graphical login, and must export every NAME from the
generated session variables file. Only variable names are compared.
"""

import subprocess
import sys

wrapper, session_vars, *names = sys.argv[1:]
assert names, "no session variable names to check"


def started_names(environment):
    result = subprocess.run(
        [wrapper, sys.executable, "-c", "import os; print('\\n'.join(os.environ))"],
        env=environment, capture_output=True, text=True,
    )
    assert result.returncode == 0, (result.returncode, result.stderr)
    return set(result.stdout.split())


# Before the login: nothing imported, so only the file can provide them.
before_login = started_names({"T3CODE_SESSION_VARS": session_vars})
missing = sorted(set(names) - before_login)
assert not missing, f"missing before login: {missing}"

# After a login imported an older copy: the file is read again anyway.
after_login = started_names({"T3CODE_SESSION_VARS": session_vars, "__HM_SESS_VARS_SOURCED": "1"})
missing = sorted(set(names) - after_login)
assert not missing, f"missing after login: {missing}"

# A missing file never keeps T3 from starting.
result = subprocess.run(
    [wrapper, sys.executable, "-c", "pass"],
    env={"T3CODE_SESSION_VARS": "/nonexistent/hm-session-vars.sh"}, capture_output=True, text=True,
)
assert result.returncode == 0 and "starting without them" in result.stderr, result
print(f"T3 session environment: {len(names)} variables passed")
