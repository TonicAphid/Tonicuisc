import base64, json, subprocess
from datetime import datetime, timedelta, timezone
REPO = "TonicAphid/Tonicuisc"
def run(*cmd, stdin=None):
    r = subprocess.run(cmd, capture_output=True, input=stdin)
    if r.returncode != 0: raise SystemExit(r.stderr.decode('utf-8','replace'))
    return r.stdout
def txt(*cmd): return run(*cmd).decode('utf-8','replace').strip()
def gh(path, method="GET", payload=None):
    cmd = ["gh","api",path]
    if method != "GET": cmd += ["--method", method]
    if payload is None: return json.loads(txt(*cmd))
    cmd += ["--input","-"]; return json.loads(run(*cmd, stdin=json.dumps(payload).encode()))
head = txt("git","rev-parse","HEAD"); parent = txt("git","rev-parse","HEAD^")
remote = gh(f"repos/{REPO}/git/ref/heads/main")["object"]["sha"]
if remote != parent: raise SystemExit("remote moved")
changed = [l for l in txt("git","diff-tree","--no-commit-id","--name-only","-r","HEAD").splitlines() if l]
entries = [{"path":p,"mode":"100644","type":"blob","sha":gh(f"repos/{REPO}/git/blobs","POST",{"content":base64.b64encode(run("git","cat-file","-p",f"HEAD:{p}")).decode(),"encoding":"base64"})["sha"]} for p in changed]
tree = gh(f"repos/{REPO}/git/trees","POST",{"base_tree":gh(f"repos/{REPO}/git/commits/{parent}")["tree"]["sha"],"tree":entries})
raw = txt("git","cat-file","-p","HEAD"); lines = raw.splitlines()
msg = "\n".join(lines[lines.index("")+1:]) + "\n"
def ident(line):
    rest = line.split(" ",1)[1]; name, tail = rest.split(" <",1); email, tail = tail.split(">",1)
    ts, tz = tail.strip().split(" "); sign = 1 if tz[0]=="+" else -1
    off = timedelta(hours=int(tz[1:3]), minutes=int(tz[3:5]))*sign
    return {"name":name,"email":email,"date":datetime.fromtimestamp(int(ts),timezone(off)).isoformat()}
commit = gh(f"repos/{REPO}/git/commits","POST",{"message":msg,"tree":tree["sha"],"parents":[parent],
    "author":ident(next(l for l in lines if l.startswith("author "))),
    "committer":ident(next(l for l in lines if l.startswith("committer ")))})
if commit["sha"] != head:
    gh(f"repos/{REPO}/git/refs/heads/main","PATCH",{"sha":remote,"force":True}); raise SystemExit("sha mismatch")
gh(f"repos/{REPO}/git/refs/heads/main","PATCH",{"sha":commit["sha"],"force":False})
print("pushed", commit["sha"][:10])
