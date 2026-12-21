import json,subprocess,collections,bisect,sys
S=sys.argv[1]; trace=sys.argv[2]; video=sys.argv[3]; markers=sys.argv[4]; off=float(sys.argv[5])
t=json.load(open(trace))
op=[e for e in t["events"] if e["name"]=="open"]; t0=op[0]["t"]
D=collections.defaultdict(dict)
for x in t["samples"]:
  if "x" in x and x["phase"]=="link": D[x["id"]][x["t"]]=x
m0=D["message.0"]; ys=[v["y"]+v["h"]/2 for v in m0.values()]; yc=sorted(ys)[len(ys)//2]
col=int(yc*3)
pts=[float(l.split()[1]) for l in open(markers)]
idx=[i for i,p in enumerate(pts) if t0-0.05 <= p+off <= t0+0.5]
W,H=2008,2854
raw=subprocess.check_output(["ffmpeg","-v","error","-i",video,"-vf",f"select='between(n,{idx[0]},{idx[-1]})',format=rgb24,crop=1:{H}:{col}:0","-fps_mode","passthrough","-f","rawvideo","pipe:1"])
n=len(raw)//(H*3)
times=sorted(m0)
def at(tq,step):
  i=bisect.bisect_right(times,tq)-step
  return None if i<0 or i>=len(times) else m0[times[i]]["x"]+m0[times[i]]["w"]
for k in range(n):
  c=raw[k*H*3:(k+1)*H*3]
  blue=[yy for yy in range(H) if c[yy*3+2]>200 and c[yy*3]<80]
  if not blue: continue
  right=max(951-yy/3 for yy in blue)
  tq=pts[idx[0]+k]+off
  print(round(tq-t0,3), "video", round(right,1), "pres(latest<=t)", at(tq,1) and round(at(tq,1),1), "pres(next)", at(tq,0) and round(at(tq,0),1))
