"""Build the real mobile container code, compare it with the MIT reference,
and decode the video and audio. Dependencies: Python 3.10+, C++17, ffmpeg with x264."""
import sys, os, subprocess, tempfile, pathlib, hashlib, json, struct, math
from fractions import Fraction
from tiktok_quality import transform
from hq_check import validate, measure, frame_filter, fmt_rate
P=pathlib.Path
root=P(__file__).resolve().parent.parent
def call(*cmd, fail=False):
    proc=subprocess.run(list(map(str,cmd)),stdout=subprocess.PIPE,stderr=subprocess.PIPE)
    if bool(proc.returncode)!=fail:
        raise RuntimeError(f"{cmd}\n{proc.returncode}\n{proc.stderr[-800:]!r}")
    return proc.stdout
def ff(*args):
    return call("ffmpeg","-hide_banner","-loglevel","error","-nostdin","-y",*args)
def dec(path,kind):
    args=("-map","0:v:0","-fps_mode","passthrough","-f","rawvideo") if kind=="video" else ("-map","0:a:0","-f","s16le")
    return ff("-max_error_rate","1","-i",path,*args,"-")
def digest(data):
    return hashlib.sha256(data).hexdigest()
def mock_layout(src,dst):
    # Turn a tail-moov prep into two mdats, a 64-bit video offset table, no
    # edit lists, a 60000 Hz movie clock, and a square-pixel pasp.
    from tiktok_quality.mp4.parser import find_box, find_box_path
    be=lambda n:struct.pack(">I",n)
    b=bytearray(src.read_bytes())
    pos,n=find_box(b,"mdat");moov,m=find_box(b,"moov")
    assert moov>pos
    def path(*tags):
        return find_box_path(b,["moov","trak","mdia","minf","stbl",*tags])
    def offsetTable(label):
        idx,size=path(label)
        return idx,size,[int.from_bytes(b[p:p+4],"big") for p in range(idx+16,idx+size,4)]
    i,z,offs=offsetTable("stco")
    split=offs[len(offs)//2]
    md,_=find_box_path(b,["moov","mvhd"])
    b[md+20:md+24]=be(60000)
    def update(where,delta):
        b[where:where+4]=be(int.from_bytes(b[where:where+4],"big")+delta)
    # Durations in mvhd, tkhd and edit lists use the movie clock.
    for name,delta in [(b"mvhd",20),(b"tkhd",24),(b"elst",12)]:
        cursor=moov
        while (cursor:=b.find(name,cursor+4))>=0:
            j=cursor+delta
            b[j:j+4]=be(60*int.from_bytes(b[j:j+4],"big"))
    def grow(parents,delta):
        for k in range(1,len(parents)+1):
            start,_=find_box_path(b,parents[:k])
            update(start,delta)
    tables=["moov","trak","mdia","minf","stbl"]
    # Data after split will move ahead by 8 bytes.
    p=moov
    while (p:=b.find(b"stco",p+4))>=0:
        for j in range(p+12,p+12+4*int.from_bytes(b[p+8:p+12],"big"),4):
            if int.from_bytes(b[j:j+4],"big")>=split:update(j,8)
    i,z,offs=offsetTable("stco")
    grow(tables,len(offs)*4)
    b[i:i+z]=be(z+4*len(offs))+b"co64"+b[i+8:i+16]+b"".join(struct.pack(">Q",v) for v in offs)
    sd,sz=path("stsd")
    grow(tables+["stsd"],16);update(sd+16,16)
    b[sd+sz:sd+sz]=be(16)+b"pasp"+be(1)+be(1)
    a=moov
    while (a:=b.find(b"edts",a+4))>=0:b[a:a+4]=b"free"
    b[pos:pos+4]=be(split-pos)
    b[split:split]=be(pos+n-split+8)+b"mdat"
    dst.write_bytes(b)
with tempfile.TemporaryDirectory() as folder:
    tmp=P(folder)
    hq=tmp/"hq"
    call(os.environ.get("CXX","c++"),"-O2","-std=c++17",*sorted((root/"Core").glob("*.cpp")),root/"Tests/driver.cpp","-o",hq)
    print(call(hq).decode().strip())
    for name,duration,count in [("one.mov",1,60),("minute.mp4",60,1800)]:
        sample=root/"Tests/Clips"/name
        info=json.loads(call("ffprobe","-v","error","-select_streams","v","-show_frames",
              "-show_entries","frame=best_effort_timestamp_time","-of","json",sample))
        pts="".join(f"{f['best_effort_timestamp_time']}\n" for f in info["frames"])
        measured=subprocess.run([str(hq),"measure",str(duration),str(count)],input=pts,
                                text=True,capture_output=True,check=True).stdout.strip()
        print(name,"input / output / fps / variable",measured)
    base=tmp/"prep.mp4"
    cases=[
        ("30","640x360",True,False),("24","360x640",False,False),
        ("60000/1001","640x360",True,False),("120","320x240",False,False),
        ("240","320x240",True,False),("30","640x360",True,True),
        ("60","1920x1080",True,False),("30","3840x2160",False,False),
        ("60","1440x2560",False,False),("120","3840x2160",True,False),
        ("60","one.mov",True,True),("30","minute.mp4",False,False)]
    summary=[]
    for idx,(rate,sz,audio,vfr) in enumerate(cases):
        print(f"\n{sz}  {rate} fps  audio={audio}  vfr={vfr}",flush=True)
        source=tmp/"source.mp4";result=tmp/f"out{idx}.mp4";expected=tmp/"ref.mp4"
        length=("0.15" if rate=="120" else "0.4") if sz in ("3840x2160","1440x2560") else "1"
        src=["-f","lavfi","-i",f"testsrc2=s={sz}:rate={rate}:duration={length}"]
        if audio: src+=["-f","lavfi","-i",f"sine=f=660:r=48000:d={length}","-c:a","aac","-b:a","192k","-ac","2"]
        if vfr:src+=["-vf","select=not(eq(mod(n\\,5)\\,2))","-fps_mode","vfr"]
        if sz in ("one.mov","minute.mp4"):
            source=root/"Tests/Clips"/sz
        else:
            ff(*src,"-c:v","libx264","-preset","ultrafast","-crf","13","-threads","4",source)
        fs,target,_,variable=measure(str(source))
        assert variable==vfr
        videoFilter="setparams=color_primaries=bt709:color_trc=bt709:colorspace=bt709,"+frame_filter(fs,target,variable)+",setsar=0,format=yuv420p"
        ff("-i",source,"-vf",videoFilter,"-c:v","libx264","-threads","4","-profile:v","high","-crf","17","-bf","0","-g",str(round(target)*2),"-r",fmt_rate(target),"-color_primaries","bt709","-color_trc","bt709","-colorspace","bt709","-movflags","+write_colr","-c:a","aac","-b:a","192k","-ar","48000","-ac","2",base)
        s=transform(str(base),str(expected),verbose=False)
        stats=call(hq,"patch",base,result).decode().strip()
        assert expected.read_bytes()==result.read_bytes(),f"reference mismatch: {stats}"
        assert validate(str(source),str(base),str(result),fmt_rate(target),False),"original verifier"
        assert digest(dec(base,"video"))==digest(dec(result,"video")),"changed decoded images"
        if audio: assert digest(dec(base,"audio"))==digest(dec(result,"audio")),"changed PCM"
        row=dict(size=sz,rate=rate,variable=vfr,audio=audio,frames=s["original_frames"],declared=s["declared_frames"],sha256=digest(result.read_bytes()))
        print("  SHA256",row["sha256"])
        summary.append(row)
        if idx==0:
            # Don't overwrite an existing file. A cancelled transfer must leave no output.
            call(hq,"patch",base,result,fail=True)
            assert expected.read_bytes()==result.read_bytes()
            bad=tmp/"damaged.mp4"
            call(hq,"cancel",base,bad,fail=True)
            assert not bad.exists()
            data=bytearray(result.read_bytes());data[-26]^=7;bad.write_bytes(data)
            call(hq,"check",base,bad,fail=True)
            bad.write_bytes(data[:-250]);call(hq,"check",base,bad,fail=True)
            mock=tmp/"multi.mp4";out=tmp/"multi-out.mp4"
            mock_layout(base,mock)
            call(hq,"patch",mock,out)
            assert b"pasp" not in out.read_bytes()
            assert digest(dec(base,"video"))==digest(dec(out,"video"))
            print("  Cancellation, no overwrite, corruption, truncation, co64, two mdat, pasp removal passed")
    print(f"\n{len(summary)} of {len(cases)} reference files match byte for byte")
    if len(sys.argv)>1:P(sys.argv[1]).write_text(json.dumps(summary,indent=2)+"\n")
