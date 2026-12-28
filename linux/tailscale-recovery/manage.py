"""Local administration only. The timer runs check.py independently."""
from datetime import datetime, timezone
import fcntl
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time

if __name__ == '__main__':
    sys.path.insert(0, str(Path(__file__).resolve().parent))
import incident

NAME = 'tailscale-recovery'
TIMER = NAME + '.timer'
SERVICE = NAME + '.service'
SOURCE = Path(__file__).resolve().parent
DEST = Path('/usr/local/lib') / NAME
UNITS = Path('/etc/systemd/system')
DATA = Path('/var/lib') / NAME
LOCK = Path('/run/tailscale-recovery-install.lock')
FILES = ('incident.py', 'check.py', 'settings.ini', SERVICE, TIMER)


def target(name):
    return (UNITS if name in (SERVICE, TIMER) else DEST) / name


def system(*args):
    subprocess.run(['systemctl', *args], check=True)


def properties(unit, *names):
    result = subprocess.run(['systemctl', 'show', unit, '-p', ','.join(names)],
                            check=True, stdout=subprocess.PIPE, text=True)
    fields = dict(line.split('=', 1) for line in result.stdout.splitlines() if '=' in line)
    period = re.search(r'OnUnitActiveUSec=([^;]+);', result.stdout)
    if period:
        fields['interval'] = period[1].strip()
    return fields


def reports():
    folder = DATA / 'incidents'
    if not folder.exists():
        return []
    return sorted((p for p in folder.iterdir() if re.fullmatch(r'[0-9]{1,18}\.json', p.name)
                   and not p.is_symlink() and p.is_file()), key=lambda p: int(p.stem), reverse=True)


def show_report(identifier):
    paths = reports()
    if identifier is not None:
        paths = [p for p in paths if p.stem == identifier]
    if not paths:
        raise SystemExit('해당 장애 보고서가 없습니다.')
    try:
        doc = incident.read_report(paths[0])
    except (ValueError, OSError):
        raise SystemExit('해당 보고서를 읽을 수 없습니다.')
    print(json.dumps(doc, ensure_ascii=False, indent=2))


def restored(doc):
    if doc.get('tsmp_restored_at'):
        return True
    # Schema 1 only stored the post-command samples.
    for sample in doc.get('after', []):
        peers = sample.get('peers', [])
        if peers and all(p.get('tsmp') == 'ok' for p in peers):
            return True
    return False


def overview(summary):
    counts = dict.fromkeys(incident.RESULTS, 0)
    invalid = recovered = responded = 0
    paths = reports()
    if not summary:
        print('ID  |  시작 시각 (UTC)  |  재시작 명령  |  확인 결과')
    for path in paths:
        try:
            doc = incident.read_report(path)
            result = doc['restart']
            natural = result == 'not_requested'
            ok = bool(doc.get('recovered_at')) if natural else restored(doc)
            start = datetime.fromtimestamp(int(path.stem), timezone.utc).strftime('%Y-%m-%d %H:%M:%S')
        except (OSError, ValueError, TypeError, AttributeError, OverflowError):
            invalid += 1
            if not summary:
                print(path.stem, '| 읽기 실패')
            continue
        counts[result] += 1
        recovered += natural and ok
        responded += not natural and ok
        if not summary:
            outcome = ('관찰 종료' if natural else 'TSMP 정상') if ok else '미확인'
            print(path.stem, start, result, outcome, sep=' | ')
    if summary:
        print(f'보고서 {len(paths)}건 (읽기 실패 {invalid}건)')
        print(f"재시작 미요청 {counts['not_requested']}건 (관찰 종료 {recovered}건)")
        print(f"명령 성공 {counts['command_ok']}건, 실패 {counts['command_failed']}건, "
              f"실행 오류 {counts['command_error']}건, 시간 초과 {counts['command_timeout']}건, "
              f"결과 미확인 {counts['planned']}건")
        print(f'재시작 요청 후 전체 TSMP 응답 확인 {responded}건')
    elif not paths:
        print('저장된 장애 보고서가 없습니다.')


def comparison():
    changed, unreadable = [], []
    for name in FILES:
        path = target(name)
        if not path.is_file():
            changed.append(name)
            continue
        try:
            if path.read_bytes() != (SOURCE / name).read_bytes():
                changed.append(name)
        except OSError:
            unreadable.append(name)
    if changed:
        print('설치본과 차이 있음 — ' + ', '.join(changed))
    if unreadable:
        print('비교 불가 — ' + ', '.join(unreadable))
    if not changed and not unreadable:
        print('설치본과 저장소 일치')


def status():
    timer = properties(TIMER, 'LoadState', 'ActiveState', 'UnitFileState', 'TimersMonotonic')
    print('타이머', timer.get('LoadState', '-'), timer.get('ActiveState', '-'),
          '부팅 자동 실행', timer.get('UnitFileState', '-'))
    if 'interval' in timer:
        print('감시 주기', timer['interval'])
    if timer.get('LoadState') != 'not-found' or DEST.exists():
        comparison()
    if timer.get('LoadState') == 'not-found':
        return
    service = properties(SERVICE, 'ActiveState', 'Result', 'ExecMainExitTimestamp')
    print('검사 서비스', service.get('ActiveState', '-'), '최근 결과', service.get('Result', '-'),
          service.get('ExecMainExitTimestamp', ''))
    if os.geteuid():
        print('감시 상세 정보는 sudo ./run.sh status 로 확인하세요.')
        return
    print('저장된 보고서', len(reports()), '건')
    try:
        state = json.loads((DATA / 'state.json').read_text())
        age = int(time.time()) - state['at']
        policy = state.get('policy', [])
        history = state.get('history', [])
        sample = history[-1] if history else {}
        print('최근 검사 기록', age, '초 전', '(갱신 지연)' if age > 150 else '')
        if state.get('last_check_ok'):
            print('최근 검사 완료(판정 가능)', datetime.fromtimestamp(state['last_check_ok'], timezone.utc).isoformat())
        now = int(time.time())
        renewed = state.get('retry_after_success')
        attempts = [t for t in state.get('attempts', []) if now - t < 3600]
        print('최근 60분 재시작 요청', len(attempts), '/ 2')
        remaining = 0
        if len(policy) >= 5:
            threshold = max(3, policy[-2]) if renewed else policy[-2]
            print(f"감시 대상 {len(policy)-4}대, 연속 실패 {state['count']} / {threshold}")
            if state.get('last'):
                remaining = state['last'] + policy[-1]*60 - now
                if renewed:
                    remaining = max(remaining, renewed + max(30, policy[-1])*60 - now)
        if state.get('last'):
            print('마지막 재시작 요청', datetime.fromtimestamp(state['last'], timezone.utc).isoformat())
            if len(attempts) >= 2:
                remaining = max(remaining, attempts[-2] + 3600 - now)
            print('남은 대기 시간', max(0, int(remaining)), '초')
        retry = 'SSH 재정체 확인 필요' if renewed else '명령 실패 후 재시도 대기'
        print('재시작 잠금', '켜짐' if state.get('locked') else '꺼짐',
              retry if state.get('retry') else '')
        for row in sample.get('peers', []):
            print('peer', row['peer'], 'TSMP', row['tsmp'], 'DISCO', row.get('disco', '-'),
                  'SSH 정체', '있음' if row.get('ssh_stalls') else '없음')
        if sample.get('other_ssh'):
            print('감시 대상 외 SSH 세션이 있어 자동 재시작을 보류했습니다.')
        if sample.get('errors'):
            print('검사 오류', ', '.join(sample['errors']))
    except FileNotFoundError:
        print('아직 검사 기록이 없습니다.')
    except (ValueError, KeyError, TypeError, AttributeError, OverflowError, OSError):
        raise SystemExit('감시 상태 파일을 읽을 수 없습니다.')


def replace_file(source, destination):
    # Rename within the destination filesystem, including for units under /etc.
    with tempfile.TemporaryDirectory(dir=destination.parent) as folder:
        tmp = Path(folder) / destination.name
        shutil.copy2(source, tmp)
        tmp.replace(destination)


def prepare(stage):
    for tool in ('tailscale', 'ss', 'systemctl', 'systemd-analyze', 'journalctl'):
        if not shutil.which(tool):
            raise SystemExit('필수 명령을 찾지 못했습니다 — ' + tool)
    for name in FILES:
        source = SOURCE / name
        if source.is_symlink() or not source.is_file():
            raise SystemExit('설치 파일 확인 필요 — ' + name)
        shutil.copyfile(source, stage / name)
        (stage / name).chmod(0o600 if name == 'settings.ini' else 0o644)
    subprocess.run(['/usr/bin/python3', '-IB', stage / 'check.py', 'validate', stage / 'settings.ini'],
                   check=True)
    subprocess.run(['systemd-analyze', 'verify', '--man=no', stage / SERVICE, stage / TIMER], check=True)


def install():
    DEST.mkdir(mode=0o755, exist_ok=True)
    if DEST.is_symlink() or DEST.stat().st_uid != os.geteuid() or DEST.stat().st_mode & 0o022:
        raise SystemExit('설치 디렉터리의 소유자와 쓰기 권한을 확인하세요.')
    with tempfile.TemporaryDirectory(dir=DEST) as folder:
        stage = Path(folder)
        prepare(stage)
        timer = properties(TIMER, 'LoadState', 'ActiveState', 'UnitFileState')
        loaded = timer.get('LoadState') == 'loaded'
        enabled = timer.get('UnitFileState') == 'enabled'
        active = timer.get('ActiveState') == 'active'
        if timer.get('LoadState') not in ('loaded', 'not-found') or (
                loaded and (timer.get('UnitFileState') not in ('enabled', 'disabled')
                            or timer.get('ActiveState') not in ('active', 'inactive', 'failed'))):
            raise SystemExit('기존 타이머 상태를 확인하세요. 설치를 중단합니다.')
        for name in FILES:
            path = target(name)
            if path.is_symlink() or (path.exists() and not path.is_file()):
                raise SystemExit('설치 대상 경로 확인 필요 — ' + name)
        backup = Path(tempfile.mkdtemp(prefix='.backup-', dir=DEST))
        changed = []
        enabling = stopping = False
        try:
            for name in FILES:
                if target(name).exists():
                    shutil.copy2(target(name), backup / name)
            if loaded:
                stopping = True
                system('stop', TIMER, SERVICE)
            for name in FILES:
                replace_file(stage / name, target(name))
                changed.append(name)
            system('daemon-reload')
            enabling = True
            system('enable', '--now', TIMER)
            system('is-active', '--quiet', TIMER)
            system('is-enabled', '--quiet', TIMER)
        except BaseException:
            try:
                if enabling and not enabled:
                    system('disable', '--now', TIMER)
                elif enabling:
                    system('stop', TIMER)
                for name in reversed(changed):
                    if (backup / name).exists():
                        replace_file(backup / name, target(name))
                    else:
                        target(name).unlink(missing_ok=True)
                if changed:
                    system('daemon-reload')
                if active and stopping:
                    system('start', TIMER)
                    system('is-active', '--quiet', TIMER)
                print('설치 실패. 기존 파일과 타이머 상태를 복원했습니다.', file=sys.stderr)
            except BaseException:
                print('복원 실패. 백업 위치', backup, file=sys.stderr)
                raise
            shutil.rmtree(backup)
            raise
        shutil.rmtree(backup)
        print('설치 완료. 타이머 활성화 및 부팅 자동 실행을 확인했습니다.')


def main(command, identifier=None):
    if command == 'status':
        status()
        return
    if os.geteuid():
        raise SystemExit('sudo로 실행하세요.')
    if command == 'report':
        show_report(identifier)
    elif command in ('reports', 'summary'):
        overview(command == 'summary')
    elif command in ('on', 'off'):
        with LOCK.open('a') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            if command == 'on':
                install()
            else:
                if target(TIMER).is_file():
                    system('disable', '--now', TIMER)
                    system('stop', SERVICE)
                print('자동 복구 꺼짐. tailscaled는 그대로 유지됩니다.')
    else:
        raise SystemExit('run.sh를 사용하세요.')


if __name__ == '__main__':
    try:
        main(*sys.argv[1:])
    except BlockingIOError:
        sys.exit('다른 설치 또는 중지 작업이 진행 중입니다.')
    except (OSError, subprocess.SubprocessError) as exc:
        sys.exit('관리 명령 실패 — ' + type(exc).__name__)
