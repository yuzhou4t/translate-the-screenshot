"""Install this user's deterministic daily importer as a macOS LaunchAgent."""
import argparse
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import uuid
import os

from usage_history import atomic_json


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--windows-target', required=True)
    p.add_argument('--windows-python', required=True)
    p.add_argument('--windows-directory', required=True)
    p.add_argument('--windows-device-id', required=True)
    p.add_argument('--ego', required=True)
    a = p.parse_args()
    root = Path(__file__).resolve().parent.parent
    support = Path.home()/'Library/Application Support/TTS'
    dest = support/'UsageSync'
    dest.mkdir(parents=True, exist_ok=True)
    for name in ['usage_history.py', 'usage_history_sync.py', 'usage_history_cursor.mjs', 'cursor_history.py', 'native_usage.py', 'codex_timing.py', 'antigravity_speed.py']:
        shutil.copy2(root/'scripts'/name, dest/name)
    shutil.copy2(root/'App/Resources/cc-switch-usage.sql', dest/'cc-switch-usage.sql')
    config_path = dest/'config.json'
    # Share the app's device identity (a small persistent private file).
    device_file = support/'UsageHistory/device-id.txt'
    device_file.parent.mkdir(parents=True, exist_ok=True)
    if not device_file.exists():
        device_file.write_text(str(uuid.uuid4()))
    config = dict(python=sys.executable, directory=str(support/'UsageHistory'), database=str(Path.home()/'.cc-switch/cc-switch.db'),
        sql=str(dest/'cc-switch-usage.sql'), deviceID=device_file.read_text().strip(), ego=a.ego,
        windows=dict(target=a.windows_target, python=a.windows_python,deviceID=a.windows_device_id,
            script=a.windows_directory+'\\usage_history.py',output=a.windows_directory+'\\windows-usage.json'))
    atomic_json(config_path, config)
    config_path.chmod(0o600)
    label = 'com.yuzhou4tc.tts.usage-history'
    agent = Path.home()/'Library/LaunchAgents'/(label+'.plist')
    # Local counters are daily. Only the account export uses the 15th.
    # RunAtLoad covers a login after the scheduled day; failures retry at most once a day.
    definition = dict(Label=label, ProgramArguments=[sys.executable,str(dest/'usage_history_sync.py'),
        '--config',str(config_path)], RunAtLoad=True,
        StartCalendarInterval=dict(Hour=9,Minute=10),EnvironmentVariables=dict(TZ='Asia/Shanghai'),
        StandardOutPath='/dev/null',StandardErrorPath='/dev/null',ProcessType='Background')
    if agent.exists():
        old = plistlib.loads(agent.read_bytes())
        if old.get('Label') != label or 'UsageSync/usage_history_sync.py' not in ' '.join(old.get('ProgramArguments', [])):
            raise RuntimeError('Existing LaunchAgent belongs to another job')
        subprocess.run(['launchctl','bootout','gui/'+str(os.getuid()),str(agent)],capture_output=True)
    agent.parent.mkdir(parents=True,exist_ok=True)
    agent.write_bytes(plistlib.dumps(definition))
    subprocess.run(['launchctl','bootstrap','gui/'+str(os.getuid()),str(agent)],check=True)
    print(json.dumps(dict(agent=label, config=str(config_path))))


if __name__ == '__main__':
    main()
