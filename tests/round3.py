#!/usr/bin/env python3
"""agent-kit 02f9f3a 离线验收与恢复回归。用法见复审文档。

只运行自己信任的 kit 版本。测试执行仓库的 Bash 脚本与自带模拟服务。
每项使用独立临时 Git 仓库、临时 HOME 和虚拟审批名。不会启动真实训练或发布。
返回 0 表示全部满足预期，1 表示发现差异，2 表示测试前提或环境异常。
"""
from pathlib import Path
from concurrent.futures import ThreadPoolExecutor
import argparse
import hashlib
import json
import shutil
import subprocess
import tempfile
import time

def save(p, obj):
    p.write_text(json.dumps(obj, ensure_ascii=False), encoding='utf-8')

def read(p):
    return json.loads(p.read_text(encoding='utf-8'))

def require(expr, detail):
    if not expr:
        raise RuntimeError(detail)

def put(p, s):
    p.write_text(s, encoding='utf-8')

def run_case(source, entry):
    key, title = entry
    with tempfile.TemporaryDirectory(prefix='ak26-', dir='/tmp') as raw:
        root = Path(raw)
        kit, repo, tools, home = [root / i for i in ('kit','repo','bin','home')]
        for folder in (kit,repo,tools,home):
            folder.mkdir()
        for name in ('lib.sh','models.env','bin/orca-worker','bin/orca-fanout',
                     'bin/orca-accept','tests/fake-orca','bin/codex-review',
                     'rules/CODEX.md','schemas/review.json','bin/worktree-new',
                     'bin/project-init','bin/ccf-init','rules/CLAUDE.md',
                     'rules/GEMINI.md','templates/routing-block.md'):
            original = source/name
            require(original.is_file() and source in original.resolve().parents, name)
            dst = kit/name
            dst.parent.mkdir(exist_ok=True)
            shutil.copyfile(original,dst)
            dst.chmod(0o700)
        fake = tools/'orca'
        shutil.copy(kit/'tests/fake-orca',fake)
        for cli in ['codex','claude','agy','gemini','orca-ide']:
            put(tools/cli,'#!/bin/sh\nexit 97\n')
            (tools/cli).chmod(0o700)
        state = root/'service.json'
        calls = root/'calls.jsonl'
        env = dict(HOME=str(home),PATH=f'{tools}:/usr/bin:/bin',LC_ALL='C.UTF-8',
                   AGENT_KIT=str(kit), TMPDIR=str(root), ORCA_CLI_COMMAND=str(fake),
                   FAKE_ORCA_STATE=str(state), FAKE_ORCA_CALLS=str(calls),
                   GIT_ALLOW_PROTOCOL='file', GIT_CONFIG_NOSYSTEM='1',
                   GIT_CONFIG_GLOBAL='/dev/null', GIT_TERMINAL_PROMPT='0')
        def run(*argv, expect=(0,), **opts):
            p = subprocess.run(argv, env=dict(env,**opts), cwd=repo,
                               text=True, capture_output=True, timeout=75,
                               stdin=subprocess.DEVNULL)
            require(p.returncode in expect, f'{Path(argv[0]).name} rc={p.returncode} {p.stderr[-260:]}')
            return p
        run('git','init','-q')
        run('git','config','user.email','test@example.invalid')
        run('git','config','user.name','fixture')
        program = repo/'sample.txt'
        put(program,'v1\n')
        run('git','add','sample.txt')
        run('git','commit','-qm','fixture')
        if key=='R21':
            # 在本次临时仓库内，模拟另一个本地工具先一步占用同一名称。
            # 替身限定在该临时 HOME 旁的固定测试路径，不接收外部目的地。
            put(tools/'git',"""#!/bin/bash
set -eu
if [[ "$*" == *"worktree add -b demo "* ]]; then
  [[ "$PWD" == "$TMPDIR/repo" && "$TMPDIR" == /tmp/ak26-* ]] || exit 99
  /usr/bin/git branch demo HEAD
  mkdir -p "$TMPDIR/repo.worktrees/demo"
  printf fixture > "$TMPDIR/repo.worktrees/demo/OTHER.txt"
  touch "$TMPDIR/injected"
fi
exec /usr/bin/git "$@"
""")
            (tools/'git').chmod(0o700)
            a=run(kit/'bin/worktree-new',repo,'demo',ORCA_CLI_COMMAND='',expect=(1,2,3))
            require((root/'injected').exists(),'测试未触发同名竞争')
            other=(root/'repo.worktrees/demo/OTHER.txt')
            keep=other.is_file() and other.read_text()=='fixture'
            branch=run('git','show-ref','--verify','--quiet','refs/heads/demo',expect=(0,1)).returncode==0
            return keep and branch,f'建树退出 {a.returncode}，外部标记及分支保留 {keep}/{branch}'
        if key=='R22':
            put(repo/'GEMINI.md','')
            put(repo/'CLAUDE.md','mine')
            names=['CLAUDE.md','GEMINI.md','AGENTS.md','.worktreeinclude']
            def sample():
                return [(repo/n).read_bytes() if (repo/n).is_file() else None for n in names]
            original=sample()
            run(kit/'bin/project-init',repo)
            run('git','checkout','-qb','next')
            installed=sample()
            require(installed!=original,'未注入规则')
            a=run(kit/'bin/project-init','--remove',repo,expect=(0,1,2,3))
            final=sample()
            ok=final==(original if a.returncode==0 else installed)
            return ok,f'切分支后卸载退出 {a.returncode}，与安装前不同的文件 {[n for n,x,y in zip(names,original,final) if x!=y]}'
        if key in ('R23','R24'):
            fixture=root/'local-source'
            spec=fixture/'skills/foo/SKILL.md'
            spec.parent.mkdir(parents=True)
            put(spec,'---\nname: foo\ndescription: local test only\n---\nInitial.\n')
            run('git','-C',fixture,'init','-q')
            run('git','-C',fixture,'add','.')
            run('git','-C',fixture,'-c','user.name=fixture','-c','user.email=test@example.invalid','commit','-qm','initial')
            args=[kit/'bin/ccf-init','--from-dir',fixture]
            if key=='R23':
                put(spec,spec.read_text()+'uncommitted\n')
                args+=['--rev','does-not-exist','local/test#foo']
            else:
                args+=['local/test#foo,missing']
            a=run(*args,expect=(0,1,2,3,4))
            installed=(repo/'.agents/skills/foo/SKILL.md').exists()
            return a.returncode!=0 and not installed,f'离线安装退出 {a.returncode}，首项已写入 {installed}'
        if key in ('R16','R17','R18','R19','R20'):
            put(tools/'codex',"""#!/usr/bin/env python3
import os, sys
from pathlib import Path
Path(sys.argv[sys.argv.index('-o')+1]).write_text(os.environ['MOCK_RESULT'])
sys.exit(int(os.environ.get('MOCK_EXIT','0')))
""")
            passed=dict(verdict='pass',round=1,scope='fixture',blockers=0,nits=0,findings=[],previous=[])
            blocked=dict(passed, verdict='block',blockers=1,findings=[dict(
                severity='BLOCKER',title='zero divisor',where='a.py:1',trigger='run a.py',
                impact='crash',fix='use a nonzero divisor',runnable=True)])
            def review(result,*args,code='0'):
                return run(kit/'bin/codex-review','--json',*args,MOCK_RESULT=json.dumps(result),
                           MOCK_EXIT=code,expect=(0,2,4,5))
            def records():
                return read(repo/'.git/agent-kit/review-state.json')
            if key=='R16':
                (repo/'测试').mkdir()
                put(repo/'.env','ROOT_DUMMY_3502\n')
                put(repo/'测试/.env','SYNTHETIC_ONLY_7610\n')
                run('git','add','.env','测试/.env')
                review(passed)
                record=next(iter(records().values()))
                patch=(Path(record['log_dir'])/'diff.patch').read_text()
                markers=['ROOT_DUMMY_3502' in patch,'SYNTHETIC_ONLY_7610' in patch]
                return not any(markers),f'根及中文目录中无害标记进入补丁 {markers}'
            put(repo/'a.py','x=1/0\n')
            run('git','add','a.py')
            flag=['--staged'] if key=='R19' else []
            if key=='R18':
                a=review(blocked,'--task-id','修复甲')
                b=review(blocked,'--task-id','核对乙')
                n=len(records())
                return n==2 and a.returncode==b.returncode==4, f'两个中文任务保存为 {n} 个范围，退出 {a.returncode}/{b.returncode}'
            require(review(blocked,*flag).returncode==4,'第一轮未阻断')
            def closed(text):
                return dict(passed,round=2,previous=[dict(status='fixed',ref='P1',evidence=text)])
            if key=='R20':
                b=review(closed('a.py:1'),code='3')
                require(b.returncode==2,'未识别模拟调用故障')
                put(repo/'a.py','x=1/1\n')
                run('python3','-I','a.py')
                c=review(closed('a.py:1 nonzero divisor'))
                st=next(iter(records().values()))
                attempts=[(i['round'],i['state']) for i in st.get('attempts',[])]
                return c.returncode==0 and attempts==[(1,'done'),(2,'failed'),(2,'done')],f'重试退出 {c.returncode}，记录 {attempts}'
            put(repo/'note.md','unrelated\n')
            if key=='R19':
                run('git','add','note.md')
                put(repo/'a.py','x=1/1\n# unstaged only\n')
                require(run('git','show',':a.py').stdout=='x=1/0\n','暂存区前提异常')
                r=review(closed('a.py:2 guard added'),*flag)
            else:
                r=review(closed('note.md:1'))
                check=run('python3','-I','a.py',expect=(1,))
                require('ZeroDivisionError' in check.stderr,'缺陷已消失')
            return r.returncode in (2,5),f'原候选错误仍存在，复审退出 {r.returncode}'
        data, product, report = [root/s for s in ('input.csv','predictions.csv','result_report.md')]
        put(data,'A\n')
        put(product,'A,1\n')
        put(report,'No improvement observed.\n')
        registry = root/'registry.json'
        reg = {'version':'1','checks':{
            'ok': {'argv':['python3','-c','print("ok")'], 'expectExit':0},
            'bad':{'argv':['python3','-c','raise SystemExit(1)'], 'expectExit':0},
            'seven':{'argv':['python3','-c','raise SystemExit(7)'], 'expectExit':7},
            'change':{'argv':['python3','-c','from pathlib import Path; Path("sample.txt").write_text("v2")'], 'expectExit':0},
        }}
        save(registry,reg)
        plan = root/'plan.conf'
        def task(name, dep=None):
            desc = dict(up='上游检查',use='复用已验收结果',scale='扩大实验',publish='发布报告',report='分析负结果')[name]
            put(root/(name+'.md'),f'目标：{desc}\n判定：pytest -q 全过\n')
            return (f'[task.{name}]\ntitle = "{desc}"\nslot = "worker"\n'
                    f'spec = "{name}.md"\ndeps = {json.dumps([dep] if dep else [])}\n'
                    f'writes = ["{name}/"]\n')
        settings = '[run]\nobjective = "offline-audit"\n'+task('up')
        if key in ('A01','A02','A03','A04','A05','A06'):
            settings += task('scale','up:approved')+'action="scale"\ntarget="pilot"\nbudget=2\nunit="jobs"\n'
            if key=='A01':
                settings += task('publish','up:approved')+'action="publish"\ntarget="journal"\nbudget=1\nunit="messages"\n'
        elif key == 'R08':
            settings += task('scale','up:approved')+task('publish','up:approved')
        elif key in ('R03','R09'):
            settings += task('report','up:reported')+task('use','up:accepted')
        elif key not in ('R12','R13','A30'):
            settings += task('use','up:accepted')
        put(plan,settings)
        def fan(*args,**opts):
            return run(kit/'bin/orca-fanout','--json',*args,plan,**opts)
        if key in ('R12','R13','A30'):
            preset={'runs':{'r':{'objective':'offline-audit'}},'tasks':{'r':{}},
                    'workers':{'r':[]},'current':'r','next':1,'messages':[],'sends':[]}
            if key=='R13':
                preset['tasks']['r']['prior']={'id':'prior','title':'上游检查','status':'ready',
                      'deps':[],'spec':'unrelated pre-existing task','notes':[]}
            save(state,preset)
            mode={'FAKE_ORCA_TASK_SPEC_IN_LIST':'1' if key=='R12' else '0'}
            fault={'FAKE_ORCA_DROP_RECEIPT_SUB':'task-create'} if key!='R13' else {'FAKE_ORCA_FAIL_SUB':'task-create'}
            fan('--create-only','--run','r',expect=(2,),**mode,**fault)
            require(len(read(state)['tasks']['r'])==1,'首轮远端数量不符')
            res=fan('--create-only','--run','r',expect=(0,2,3),**mode)
            ids=sorted(read(state)['tasks']['r'])
            if key=='A30':
                require(res.returncode==2 and len(ids)==1,'唯一候选缺简报时必须等待')
                again=json.loads(fan('--create-only','--run','r',FAKE_ORCA_TASK_SPEC_IN_LIST='1').stdout)
                return again['tasks']['up']['taskId']==ids[0] and len(read(state)['tasks']['r'])==1,'等到完整简报后恢复原 Task'
            if key=='R12':
                return len(ids)==1, f'重试退出 {res.returncode}，服务端 Task 数 {len(ids)}'
            used = json.loads(res.stdout)['tasks']['up']['taskId'] if res.returncode==0 else None
            return used!='prior', f'重试退出 {res.returncode}，认领 ID {used}'
        if key=='A17':
            put(root/'up.md','目标：单元检查\n- **判定**：check:bad 全过\n')
        if key=='A07':
            first=json.loads(fan('--create-only').stdout)
            other=root/'other'
            other.mkdir()
            run('git','-C',other,'init','-q')
            res=subprocess.run([kit/'bin/orca-fanout','--create-only','--json',plan],env=env,cwd=other,capture_output=True,check=True)
            return json.loads(res.stdout)['run']!=first['run'], '同一计划按项目分离 Run'
        first=json.loads(fan().stdout)
        require([d['name'] for d in first['dispatched']]==['up'],'首轮没有只派上游')
        sim=read(state)
        rid=next(iter(sim['workers']))
        worker=sim['workers'][rid][0]
        tid, did=worker['taskId'],worker['dispatchId']
        sim['tasks'][rid][tid]['status']='completed'
        worker.update(state='succeeded',liveness='exited')
        save(state,sim)
        def accept(*args,expect=(0,),kind='accepted'):
            res=run(kit/'bin/orca-accept','--json','--kind',kind,'--run',rid,'--task',tid,
                    '--dispatch',did,'--tree',repo,*args,expect=expect)
            return res.returncode,json.loads(res.stdout or '{}')
        if key=='A08':
            reg['checks']['ok']['argv']=['python3','-c','import os; print("SYNTHETIC_LOG_492");assert "AGENT_KIT" not in os.environ;open(os.environ["AK_CHECK_OUTPUT"]+"/out","w")']
            save(registry,reg)
        if key in ('R11','A21'):
            put(repo/'.env','DEMO=ONLY_A_SYNTHETIC_MARKER_26457\n')
        if key=='A22':
            program.write_bytes(b'\x00SYNTHETIC_BLOB')
            (repo/'other.bin').write_bytes(b'\x00MORE_DATA')
        if key=='A23':
            put(program, 'SYNTHETIC_PREVIOUS_CONTENT')
            run('git','commit','-am','old name')
            program.rename(repo/'.env')
        if key=='A14':
            put(repo/'.env','SYNTHETIC_ORIGINAL')
            run('git','add','.env')
            run('git','commit','-qm','protected file')
            run('git','mv','.env','demo.txt')
            reg['checks']['ok']['argv']=['python3','-c','import os;assert not os.path.exists("demo.txt")']
            save(registry,reg)
        if key=='R09':
            put(report,'')
        check={'R03':'bad','R10':'seven','R14':'change'}.get(key,'ok')
        kwargs=['--registry',registry,'--check-id',check,'--input',data,'--artifact',product]
        if key=='A17':
            rc,rec=accept(*kwargs,expect=(0,1,2,4))
            return rc!=0 and not json.loads(fan().stdout)['launched'], '不能用其他同名或无关检查验收'
        if key=='A14':
            rc,rec=accept(*kwargs,'--snapshot-tree',expect=(0,1,2,4))
            return rc==0 and rec.get('needsCheck') and not json.loads(fan().stdout)['launched'], '改名后的凭据不进入冻结输入或补丁，清单待核'
        if key in ('A22','A23'):
            rc,rec=accept(*kwargs,'--snapshot-tree')
            patch=next(Path(a['path']) for a in rec['artifacts'] if a['role']=='snapshot_patch')
            return rec.get('needsCheck') and not patch.read_bytes() and not json.loads(fan().stdout)['launched'], '排除敏感改名和二进制两端，暂停交接'
        if key in ('R03','R09'):
            rc,rec=accept(*kwargs,'--report-file',report,kind='reported',
                          expect=(4,) if key=='R09' else (0,))
        else:
            if key in ('R11','R14','A31'):
                kwargs.append('--snapshot-tree')
            rc,rec=accept(*kwargs,expect=(0,1,2,4) if key=='R14' else (0,))
            if key=='R14' and rc!=0:
                return True, f'候选改变，验收退出 {rc}'
            require(rec.get('passed') is True,'独立检查应通过')
        if key=='R11':
            patch=next(Path(a['path']) for a in rec['artifacts'] if a['role']=='snapshot_patch')
            seen='ONLY_A_SYNTHETIC_MARKER_26457' in patch.read_text()
            return not seen, f'补丁包含无害标记 {seen}'
        if key=='A08':
            return 'SYNTHETIC_LOG_492' not in json.dumps(rec), '隔离环境与日志'
        if key=='A21':
            return rec.get('needsCheck') and not json.loads(fan().stdout)['launched'], '不生成补丁也不能忽略待核路径'
        if key=='A24':
            worker['state']='failed'
            save(state,sim)
        if key=='A25':
            res=fan(FAKE_ORCA_MORE_WORKERS='1',expect=(0,2))
            env['FAKE_ORCA_MORE_WORKERS']='1'
            rc,_=accept(*kwargs,expect=(0,1,2))
            return res.returncode!=0 and rc!=0 and len(read(state)['workers'][rid])==1, '派发列表不完整，不能验收或启动'
        if key in ('A01','A02','A03','A04','A05','A06'):
            consumer=next(t['taskId'] for t in first['waiting'] if t['name']=='scale')
            args=['--consumer',consumer,'--action','scale','--target','pilot','--budget','2','--unit','jobs']
            _,req=accept(*args,kind='approved')
            require(req['approved'] is False,'普通调用不能自签批准')
            rid_req=req['requestId']
            permit=home/'.config/agent-kit/decisions'/(rid_req+'.json')
            permit.parent.mkdir(parents=True,exist_ok=True)
            save(permit,dict(requestId=rid_req if key!='A05' else 'other',approved=True,
                 expiresAt=int(time.time())+(-10 if key=='A02' else 120),maxBudget=1 if key=='A03' else 2,
                 unit='jobs',useLimit=1,decisionId='decision-1'))
            permit.chmod(0o600)
            if key=='A04':
                accept(*kwargs)
            if key=='A06':
                put(program,'v2\n')
            with ThreadPoolExecutor(2) as pool:
                results=list(pool.map(lambda _:json.loads(fan().stdout),range(2)))
            n=sum(x['launched'] for x in results)
            launches=read(state)['workers'][rid][1:]
            if key=='A01':
                require(n==len(launches)==1,'合法批准应恰好成功一次')
                require(launches[0]['taskId']==consumer,'消费者不符')
                msg=read(state)['tasks'][rid][consumer]['spec']
                require(any('AK-INTENT' in l for l in msg.splitlines()),'缺少创建身份')
                # 模拟执行前再次消费同一许可，不能靠重入再次授权。
                repeat=run(kit/'bin/orca-accept','_launch',kit/'state/orca/tasks'/(consumer+'.json'),
                           rid,consumer,'',expect=(0,1,2))
                require(repeat.returncode!=0,'已用许可不能再次消费')
                path=next((kit/'state/orca/handoffs').glob('*/scale.json'))
                verify=[kit/'bin/orca-accept','--verify-handoff',path,'--run',rid,'--task',consumer]
                run(*verify)
                permit.unlink()
                return run(*verify,expect=(0,1,2)).returncode!=0,'并发只放行一次，撤销决定后无法执行'
            return n==len(launches)==0,'无有效许可不派工'
        if key=='A09':
            src=Path(rec['tree'])
            require(src==repo,'未绑定工作树')
            path=Path(rec['recordPath'])
            old=path.read_bytes()
            accept(*kwargs,kind='reported',*['--report-file',report])
            return path.read_bytes()==old and json.loads(fan().stdout)['launched']==1,'同任务报告与验收分别保存'
        if key=='A10':
            reg['checks']['ok'].update(argv=['no-such-binary-493583'],expectExit=127)
            save(registry,reg)
            rc,failed=accept(*kwargs,expect=(0,1,2,4))
            return rc!=0 and failed.get('passed') is not True and not json.loads(fan().stdout)['launched'],'无法执行不视为预期退出'
        if key in ('A18','A26','A27','A28','A29','A31'):
            result=json.loads(fan().stdout)
            consumer=result['dispatched'][0]['taskId']
            path=next((kit/'state/orca/handoffs').glob('*/use.json'))
            args=[kit/'bin/orca-accept','--verify-handoff',path,'--run',rid,'--task',consumer]
            if key=='A31':
                child=root/'child'
                run('git','worktree','add','-q','--detach',child,'HEAD')
                def verify_child():
                    return subprocess.run(args,cwd=child,env=env,timeout=30,capture_output=True).returncode
                require(verify_child()==0,'同基线的真实子树应可接收')
                run('git','-C',child,'commit','-qm','different head','--allow-empty')
                return verify_child()!=0,'子树提交基线变化后拒绝补丁交接'
            first=run(*args,expect=(0,1,2))
            if key=='A29':
                worker_state=read(state)
                worker_state['workers'][rid].append(dict(worker,dispatchId='late',retryOf=did))
                save(state,worker_state)
            else:
                put(dict(A18=product,A26=program,A27=data,A28=registry)[key],'{}')
            again=run(*args,expect=(0,1,2))
            return first.returncode==0 and again.returncode!=0, '工作开始前核对实际所读文件'
        if key=='A19':
            path=Path(rec['recordPath'])
            doc=read(path)
            del doc['inputs']
            # 模拟摘要有效、但新协议所需字段缺失的历史记录。
            raw=json.dumps(doc).encode()
            key_sha=hashlib.sha256(raw).hexdigest()
            (path.parent/(key_sha+'.json')).write_bytes(raw)
            current=path.parent/'current'
            current.chmod(0o600)
            current.write_text(key_sha)
        if key=='A20':
            note_failure=fan(FAKE_ORCA_FAIL_NOTE='1')
            require(json.loads(note_failure.stdout)['launched']==0,'必要通知失败仍派工')
            consumer=first['waiting'][0]['taskId']
            spec=read(state)['tasks'][rid][consumer]['spec']
            direct=run(kit/'bin/orca-worker','--task',consumer,'--run',rid,'--raw',spec,expect=(0,1,2))
            return direct.returncode!=0 and len(read(state)['workers'][rid])==1, '通知失败后绕过调度器也不能启动'
        if key=='A11':
            path=kit/'state/orca/reservations/next.json'
            path.parent.mkdir(exist_ok=True)
            save(path,dict(project=str(repo),runId=rid,taskId=tid,dispatchId='missing-successor',retryOf=did))
        if key=='A12':
            worker['stopReason']='lost'
            save(state,sim)
        if key=='A13':
            worker['workspace']=str(root/'gone')
            save(state,sim)
        if key=='A15':
            sim['tasks'][rid][tid]['spec']='other'
            save(state,sim)
            retry=fan('--create-only',expect=(0,2))
            return retry.returncode==2,'复用前核对远端任务'
        if key=='A16':
            sim['workers'][rid]=[]
            sim['tasks'][rid][tid]['status']='dispatched'
            consumer=first['waiting'][0]['taskId']
            sim['tasks'][rid][consumer]['status']='ready'
            save(state,sim)
            res=json.loads(fan('--max-concurrent','1').stdout)
            return res['activeBefore']==1 and res['launched']==0, '列表不可见仍预留名额'
        if key=='R02':
            put(product,'B,1\n')
        if key=='R04':
            put(program,'v2\n')
        if key=='R05':
            put(data,'B\n')
        if key=='R06':
            reg['checks']['ok']['argv']=['python3','-c','raise SystemExit(1)']
            save(registry,reg)
        if key=='R07':
            sim['workers'][rid].append(dict(worker,dispatchId='next-fixture',retryOf=did))
            save(state,sim)
        if key=='R08':
            accept('--approve-by','fixture-only','--action','scale','--budget','1',kind='approved')
        opts={'FAKE_ORCA_FAIL_SUB':'task-update'} if key=='R15' else {}
        result=fan(**opts,expect=(0,2,3) if key=='R15' else (0,))
        final=read(state)
        launched=sorted(w['taskId'] for w in final['workers'][rid] if w['taskId']!=tid)
        names={d['taskId']:d['name'] for d in json.loads(result.stdout or '{}').get('dispatched',[])}
        require(all(t in names for t in launched),'实际派工与回执不符')
        actual=sorted(names[t] for t in launched)
        if key=='R15':
            require(any('task-update' in json.loads(line) for line in calls.read_text().splitlines()),
                    '没有触发模拟交接失败')
        expected={'R01':['use'],'R03':['report'],'R08':['scale'],'R10':['use']}.get(key,[])
        ok=actual==expected
        if key=='R08':
            ok='publish' not in actual
        return ok, f'验收退出 {rc}，实际下游 {actual}'

CASES=[
    ('A01','批准与并发单次使用'),('A02','许可过期'),('A03','超预算'),('A04','换验收记录'),
    ('A05','错误授权绑定'),('A06','换候选'),('A07','跨项目计划'),('A08','检查环境及输出'),
    ('A09','报告与验收共存'),('A10','调用异常'),
    ('A11','本地新后继尚未可见'),('A12','退出证据矛盾'),('A13','派发工作树已消失'),
    ('A14','改名凭据'),('A15','远端任务漂移'),('A16','名额预留'),('A17','Markdown 判定绑定'),
    ('A18','消费端验证交接'),('A19','验收记录缺必要字段'),('A20','交接失败后直接启动'),
    ('A21','无补丁时受保护路径仍待核'),('A22','二进制不进入补丁'),('A23','改名进入凭据路径'),
    ('A24','最近派发状态失败'),('A25','列表分页不能静默漏读'),
    ('A26','接收前代码变化'),('A27','接收前输入变化'),('A28','接收前检查变化'),('A29','接收前出现新派发'),
    ('A30','丢回执且完整简报延迟可见'),('A31','真实子树接收补丁'),
    ('R01','对照，当前验收和产物完好'),
    ('R02','对照，声明产物改变'),
    ('R03','对照，负结果只供报告'),
    ('R04','验收后工作树变化，依赖当前版本'),
    ('R05','验收后显式输入变化'),
    ('R06','验收后同名检查定义变化'),
    ('R07','模拟远端同 Task 存在新派发'),
    ('R08','只批准 scale，不能连带发布'),
    ('R09','空报告且可选检查成功'),
    ('R10','注册表预期退出 7，实际退出 7'),
    ('R11','验收快照应过滤合成的凭据标记'),
    ('R12','丢回执后列表带 spec，不应重复建 Task'),
    ('R13','创建失败后不能认领同标题的旧任务'),
    ('R14','执行检查期间工作树发生变化'),
    ('R15','上游产物通知失败，缺少可证实的交接'),
    ('R16','审查补丁应同等处理中文和英文路径'),
    ('R17','只改说明文字时，仍可复现的阻断不能关闭'),
    ('R18','两个中文任务必须分别计数'),
    ('R19','暂存区审查不得使用未暂存行证明修复'),
    ('R20','对照，调用故障后完成有效复审'),
    ('R21','建树失败时保留他方同名目录与分支'),
    ('R22','分支切换后保留规则原件或安全拒绝卸载'),
    ('R23','离线来源必须核对指定版本与实际内容'),
    ('R24','批量安装缺一项时不能部分落盘'),
]

def main():
    parser=argparse.ArgumentParser(description='可信 agent-kit 02f9f3a 的离线合成回归')
    parser.add_argument('kit',type=Path)
    parser.add_argument('--jobs',type=int,choices=(1,2,3,4),default=2)
    parser.add_argument('--only',nargs='+',choices=[x[0] for x in CASES])
    args=parser.parse_args()
    source=args.kit.resolve(strict=True)
    tests=[c for c in CASES if not args.only or c[0] in args.only]
    def one(c):
        try:
            ok,desc=run_case(source,c)
            return 'OK' if ok else 'DIFF',desc
        except Exception as e:
            return 'ERROR',str(e)
    with ThreadPoolExecutor(max_workers=args.jobs) as pool:
        out=[]
        for c,(status,msg) in zip(tests,pool.map(one,tests)):
            print(status,*c,msg,flush=True)
            out.append(status)
    print('共',len(out),'项。满足',out.count('OK'),'，差异',out.count('DIFF'),'，未判定',out.count('ERROR'))
    return 2 if 'ERROR' in out else int('DIFF' in out)

if __name__=='__main__':
    raise SystemExit(main())
