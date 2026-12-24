import sys, glob, os, struct, numpy as np, whisper, jiwer, re
from scipy.signal import resample_poly
B=sys.argv[1]; D=sys.argv[2]
def load(p):
    h=open(p,'rb').read(); i=12
    while True:
        cid=h[i:i+4]; size=struct.unpack('<I',h[i+4:i+8])[0]
        if cid==b'fmt ': fmt=struct.unpack('<H',h[i+8:i+10])[0]; sr=struct.unpack('<I',h[i+12:i+16])[0]
        if cid==b'data': break
        i+=8+size
    d=h[i+8:]
    a=np.frombuffer(d[:len(d)//4*4],dtype='<f4').copy() if fmt==3 else np.frombuffer(d[:len(d)//2*2],dtype='<i2').astype(np.float32)/32768
    return resample_poly(a,2,3).astype(np.float32) if sr==24000 else a
norm=lambda s: re.sub(r"[^a-z0-9' ]"," ",s.lower().replace("1987","nineteen eighty seven").replace("1841","eighteen forty one"))
m=whisper.load_model("small.en")
ref={t:norm(open(f"{B}/bench/{t}.txt").read()) for t in ["paragraph","five"]}
for p in sorted(glob.glob(f"{D}/*.wav")):
    t="five" if "five" in p else "paragraph"
    hyp=norm(m.transcribe(load(p),language="en",fp16=False)["text"])
    o=jiwer.process_words(" ".join(ref[t].split())," ".join(hyp.split()))
    print(f"{os.path.basename(p):45s} WER={o.wer*100:5.1f}%  del={o.deletions} ins={o.insertions} sub={o.substitutions}")
    open(p+".txt","w").write(hyp)
