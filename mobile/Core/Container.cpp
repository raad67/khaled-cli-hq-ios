// MP4 writer based on Khxxxxd/khaled-cli-hq @2352a75 (MIT), including
// tiktok_quality by Bastien GIMBERT. Only accepts prepared, non-fragmented AVC.
#include "HQ.hpp"
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <memory>
#include <stdexcept>
#include <utility>
#include <unistd.h>
#include <fcntl.h>

namespace hq {
namespace {
using B=std::vector<uint8_t>;
using U=uint32_t;
using L=uint64_t;
constexpr U mult=10, limit=MaxFrames;
const B pad{0,0,0,4,0,0,0,0};
static void require(bool v,const char *why){if(!v)throw std::runtime_error(why);}
static void check(const Progress& cb,double fraction){
    if(cb&&!cb(fraction)) throw std::runtime_error("Cancelled");
}
U u(L n){require(n<=UINT32_MAX,"MP4 field overflow");return U(n);}
U get(const B& b,size_t i){
    require(i<=b.size()&&b.size()-i>=4,"Truncated MP4 field");
    return U(b[i])<<24|U(b[i+1])<<16|U(b[i+2])<<8|b[i+3];
}
L get64(const B& b,size_t i){return L(get(b,i))<<32|get(b,i+4);}
void set(B& b,size_t i,U x){
    require(i<=b.size()&&b.size()-i>=4,"Invalid MP4 offset");
    for(int j=3;j>=0;--j){b[i+j]=x&255;x>>=8;}
}
void add(B& b,U x){size_t i=b.size();b.resize(i+4);set(b,i,x);}
void append(B& b,const B& x){b.insert(b.end(),x.begin(),x.end());}
B words(std::initializer_list<U> a){B b;for(U v:a)add(b,v);return b;}
B str(const char *s){return B(s,s+std::strlen(s));}
B sub(const B& b,size_t start,size_t end){
    require(start<=end&&end<=b.size(),"Invalid MP4 slice");
    return B(b.begin()+start,b.begin()+end);
}
B box(const char *name,const B& body) {
    B b; b.reserve(body.size()+8);add(b,u(body.size()+8));
    b.insert(b.end(),name,name+4);append(b,body);return b;
}
template<typename... Args>B boxes(const char* name,const Args&... items) {
    B b;b.reserve((items.size()+...)); (append(b,items),...);return box(name,b);
}
bool tag(const B& b,size_t pos,const char *s){
    return pos<=b.size()&&b.size()-pos>=4&&std::memcmp(b.data()+pos,s,4)==0;
}
B child(const B& b,const char *name,size_t pos=8,bool required=true,size_t nth=0){
    while(pos+8<=b.size()){
        U len=get(b,pos);
        require(len>=8&&len<=b.size()-pos,"Invalid MP4 child size");
        if(tag(b,pos+4,name) && nth--==0) return sub(b,pos,pos+len);
        pos+=len;
    }
    if(required)throw std::runtime_error(std::string("Missing MP4 box ")+name);
    return {};
}
B opt(const B& b,const char* name){return child(b,name,8,false);}
B comment(){
    B h=boxes("hdlr",words({0,0}),str("mdirappl"),B(9));
    B d=boxes("data",words({1,0}),str("TK8vY5VqBA6hUlo1yuGvNA"));
    return box("udta",boxes("meta",words({0}),h,box("ilst",box("\xa9" "cmt",d))));
}
B header(){
    B b=boxes("ftyp",str("isom"),words({512}),str("isomiso2avc1mp41"));
    append(b,box("free",{}));return b;
}
struct Reader {
    std::unique_ptr<FILE,int (*)(FILE *)> f{nullptr,fclose};
    L size;
    explicit Reader(const std::string& path):f(fopen(path.c_str(),"rb"),fclose){
        require(f&&fseeko(f.get(),0,SEEK_END)==0,"Cannot open media");
        off_t len=ftello(f.get());require(len>=8,"Empty media");size=L(len);
    }
    B read(L off,size_t n)const{
        require(off<=size&&n<=size-off&&fseeko(f.get(),off,SEEK_SET)==0,"Invalid media range");
        B b(n);require(!n||fread(b.data(),1,n,f.get())==n,"Media read failed");return b;
    }
};
struct Span{L lo,hi;};
struct Movie: Reader {
    B mvhd,video,audio,udta;
    std::vector<Span> chunks;
    L dataSize=0,moovPos=0;
    explicit Movie(const std::string& path):Reader(path) {
        B moov;
        for(L pos=0;pos<size;){
            B h=read(pos,8);L len=get(h,0),start=8;
            if(len==1){len=get64(read(pos+8,8),0);start=16;}
            if(!len)len=size-pos;
            require(len>=start&&len<=size-pos,"Invalid MP4 box length");
            if(tag(h,4,"moov")){
                require(moov.empty()&&len<=128*1024*1024&&start==8,"Unsupported movie header");
                moov=read(pos,len);moovPos=pos;
            }else if(tag(h,4,"mdat")){
                require(chunks.size()<65536,"Excessive media segments");
                if(len>start)chunks.push_back({pos+start,pos+len});
                dataSize+=len-start;
            }else if(tag(h,4,"moof"))throw std::runtime_error("Fragmented input");
            pos+=len;
        }
        require(!chunks.empty()&&!moov.empty(),"Missing movie or media data");
        mvhd=child(moov,"mvhd");udta=opt(moov,"udta");
        for(size_t i=0;i<16;i++){
            B t=child(moov,"trak",8,false,i);if(t.empty())break;
            B h=child(child(t,"mdia"),"hdlr");
            if(tag(h,16,"vide"))video=std::move(t);
            if(tag(h,16,"soun"))audio=std::move(t);
        }
        require(!video.empty(),"No video track");
    }
    L relative(L off)const{
        L dst=0;
        for(auto s:chunks){if(off>=s.lo&&off<s.hi)return dst+off-s.lo;dst+=s.hi-s.lo;}
        throw std::runtime_error("Sample points outside media");
    }
};
struct Tables {
    B tkhd,edts,mdhd,hdlr,hdr,dinf,stsd,stts,stsc,stsz,stco,stss,sdtp,ctts,sgpd,sbgp;
    bool wide=false;
    U count=0,chunkCount=0,uniform=0,scale=0;
    L duration=0;
    explicit Tables(const B& track,bool video){
        tkhd=child(track,"tkhd");edts=opt(track,"edts");auto m=child(track,"mdia");
        mdhd=child(m,"mdhd");hdlr=child(m,"hdlr");
        scale=get(mdhd,mdhd.at(8)?28:20);duration=mdhd.at(8)?get64(mdhd,32):get(mdhd,24);
        require(scale&&duration,"Missing track duration");
        B minf=child(m,"minf"),t=child(minf,"stbl");
        hdr=child(minf,video?"vmhd":"smhd");dinf=child(minf,"dinf");
        stsd=child(t,"stsd");stts=child(t,"stts");stsc=child(t,"stsc");stsz=child(t,"stsz");
        stss=opt(t,"stss");sdtp=opt(t,"sdtp");ctts=opt(t,"ctts");
        sgpd=opt(t,"sgpd");sbgp=opt(t,"sbgp");
        stco=opt(t,"stco");if(stco.empty()){wide=true;stco=child(t,"co64");}
        count=get(stsz,16);uniform=get(stsz,12);chunkCount=get(stco,12);
        require(count&&count<=mult*limit&&chunkCount&&chunkCount<=count,"Invalid MP4 sample count");
        require(stsz.size()==20+(uniform?0:4ull*count)&&stco.size()==16+(wide?8ull:4ull)*chunkCount,"Bad size or offset table");
        require(stts.size()==16+8ull*get(stts,12)&&stsc.size()==16+12ull*get(stsc,12),"Invalid timing or chunk table");
    }
    U sizeAt(U i)const{require(i<count,"Invalid sample number");return uniform?uniform:get(stsz,20+4ull*i);}
    L at(U i)const{require(i<chunkCount,"Invalid media chunk");return wide?get64(stco,16+8ull*i):get(stco,16+4ull*i);}
    B track(const B& stbl)const{return boxes("trak",tkhd,edts,boxes("mdia",mdhd,hdlr,boxes("minf",hdr,dinf,stbl)));}
    // A chunk may contain more than one sample. Check its entire byte range.
    void validateChunks(const Movie& file)const{
        U maps=get(stsc,12),index=0;
        require(maps&&get(stsc,16)==1,"Bad first media chunk");
        for(U j=0;j<maps;++j){
            U begin=get(stsc,16+12*j),end=j+1==maps?chunkCount+1:get(stsc,28+12*j);
            U per=get(stsc,20+12*j);
            require(end>begin&&end<=chunkCount+1&&per&&get(stsc,24+12*j)==1,"Bad chunk map");
            for(U ch=begin;ch<end;++ch){
                L off=at(ch-1),len=0;
                for(U i=0;i<per;++i)len+=sizeAt(index++);
                require(len&&off<file.size&&len<=file.size-off&&file.relative(off+len-1)==file.relative(off)+len-1,"Track outside media span");
            }
        }
        require(index==count,"Mismatched sample count");
    }
};
B retained(const B& sample){
    B kept;
    for(size_t p=0;p<sample.size();){
        U n=get(sample,p);
        require(n&&n<=sample.size()-p-4,"Invalid AVC unit");
        int type=sample[p+4]&31;
        if(type==1||type==5) kept.insert(kept.end(),sample.begin()+p,sample.begin()+p+4+n);
        p+=4+n;
    }
    require(!kept.empty(),"No coded picture in first video sample");return kept;
}
B videoDescription(const Tables& v,L bytes) {
    const B& st=v.stsd;
    require(tag(st,20,"avc1")&&get(st,12)==1&&st.size()>=102,"Expected AVC video");
    B config=child(st,"avcC",102);
    require(config.size()>12&&(config[12]&3)==3,"Expected 4-byte AVC lengths");
    // Match the original high profile extension, including on FFmpeg output.
    append(config,B{0xfd,0xf8,0xf8,0});set(config,0,u(config.size()));
    auto colr=child(st,"colr",102,false);
    if(colr.empty())colr=boxes("colr",str("nclx"),B{0,1,0,1,0,1,0});
    auto prev=child(st,"btrt",102,false);
    U avg=u(L(double(bytes*8)/(double(v.duration)/v.scale)));
    B btrt=box("btrt",words({0,prev.empty()?avg:get(prev,12),avg}));
    return boxes("stsd",words({0,1}),boxes("avc1",sub(st,24,102),config,colr,btrt));
}
L sumTicks(const B& table){
    L total=0;
    for(size_t i=16;i<table.size();i+=8)total+=L(get(table,i))*get(table,i+4);
    return total;
}
// FFmpeg writes a single 1000 Hz presentation edit. Apple may write multiple
// edits, 64-bit times, a different movie scale or no edit at all. Keep those intact.
void adjustAudio(Tables& a,B& mvhd,const B& vtk){
    a.hdlr=boxes("hdlr",words({0,0}),str("soun"),B(12),str("SoundHandler"),B(1));
    B elst=opt(a.edts,"elst");
    if(a.mdhd.at(8)||a.tkhd.at(8)||mvhd.at(8)||vtk.at(8)||get(mvhd,20)!=1000||
       elst.size()!=28||elst.at(8)||get(elst,12)!=1||get(elst,20)>INT32_MAX||a.count<2)return;
    U ms=get(elst,16),delay=get(elst,20),delta=get(a.stts,20);
    L dur=L(ms)*a.scale/1000,main=L(a.count-1)*delta;
    L old=sumTicks(a.stts);
    if(dur+delay>main&&dur+delay-main<=delta)
        a.stts=box("stts",words({0,2,a.count-1,delta,1,u(dur+delay-main)}));
    else {dur=a.duration;ms=u(dur*1000/a.scale);}
    set(a.tkhd,28,ms);set(a.mdhd,24,u(dur));set(mvhd,24,std::max(ms,get(vtk,28)));
    require(a.mdhd.size()>=30,"Truncated audio header");a.mdhd[28]=0x55;a.mdhd[29]=0xc4;
    L bytes=0;for(U i=0;i<a.count;i++)bytes+=a.sizeAt(i);
    L ticks=sumTicks(a.stts);require(old&&ticks,"Missing audio timing");
    U before=u(bytes*8*a.scale/old),after=u(bytes*8*a.scale/ticks);
    if(before!=after&&before)for(size_t i=0;i+4<=a.stsd.size();++i)
        if(get(a.stsd,i)==before){set(a.stsd,i,after);i+=3;}
}

struct Prepared {
    Movie m;
    Tables v;
    std::unique_ptr<Tables> a;
    B first;
    L start,rel,cut,data;
    U delta,extra;
    explicit Prepared(const std::string& path): m(path),v(m.video,true){
        require(v.count<=limit,"Clip too long");
        if(!m.audio.empty()) a.reset(new Tables(m.audio,false));
        v.validateChunks(m); if(a)a->validateChunks(m);
        require(tag(v.stsd,20,"avc1")&&v.sizeAt(0)<=64*1024*1024,"Invalid first AVC sample");
        start=v.at(0);rel=m.relative(start);first=retained(m.read(start,v.sizeAt(0)));
        cut=v.sizeAt(0)-first.size();data=m.dataSize-cut+pad.size();extra=v.count*(mult-1);
        // A flat Apple export can have no edit list at all. In that case bound
        // presentation explicitly to the real duration, in movie timescale.
        if(v.edts.empty()){
            L movieTime=v.tkhd.at(8)?get64(v.tkhd,36):get(v.tkhd,28);
            require(movieTime>0,"Missing movie duration");
            B elst=movieTime<=UINT32_MAX?words({0,1,U(movieTime),0,0x10000}):
                words({0x01000000,1,U(movieTime>>32),U(movieTime),0,0,0x10000});
            v.edts=box("edts",box("elst",elst));
        }
        delta=get(v.stts,20);require(delta,"Empty sample duration");
        L count=0;
        for(size_t i=16;i<v.stts.size();i+=8){
            count+=get(v.stts,i);
            require(get(v.stts,i+4)==delta || (i+8==v.stts.size()&&get(v.stts,i)==1),
                    "Prepared stream is not constant rate");
        }
        require(count==v.count,"Invalid time table");
        if(!v.ctts.empty()){
            require(v.ctts.size()==16+8ull*get(v.ctts,12),"Invalid timestamp table");
            for(size_t i=20;i<v.ctts.size();i+=8)require(!get(v.ctts,i),"B frames are not supported");
            v.ctts.clear(); // zero offsets are implicit for a stream with no reordering
        }
        // The optional dependency table would be short after extending stsz.
        // Random access points remain in stss.
        v.sdtp.clear();
    }
    L locate(L offset,L base) const{
        L r=m.relative(offset);
        require(r<=rel||r>=rel+v.sizeAt(0),"Overlapping samples");
        return base+r-(r>rel?cut:0);
    }
    B offsets(const Tables& t,bool video,L base,bool wide)const{
        U n=t.chunkCount+(video?extra:0);
        B b=words({0,n});b.reserve(8ull+(wide?8ull:4ull)*n);
        auto put=[&](L val){if(wide)add(b,val>>32);else require(val<=UINT32_MAX,"Offset overflow");add(b,U(val));};
        for(U j=0;j<t.chunkCount;j++)put(locate(t.at(j),base));
        if(video)for(U j=0;j<extra;j++)put(base+data-pad.size());
        return box(wide?"co64":"stco",b);
    }
    B rebuild(L base,bool wide) const{
        B mvhd=m.mvhd;
        B sz=words({0,0,v.count+extra,u(first.size())});
        L bytes=first.size();sz.reserve(12+4ull*(v.count+extra));
        for(U i=1;i<v.count;i++){U n=v.sizeAt(i);bytes+=n;add(sz,n);}
        for(U i=0;i<extra;i++)add(sz,u(pad.size()));
        B sc=v.stsc;add(sc,v.chunkCount+1);add(sc,1);add(sc,1);set(sc,0,u(sc.size()));set(sc,12,get(sc,12)+1);
        B ts=box("stts",words({0,2,v.count,delta,extra,delta}));
        auto vt=v.track(boxes("stbl",videoDescription(v,bytes),ts,v.stss,v.sdtp,v.ctts,sc,box("stsz",sz),offsets(v,true,base,wide)));
        B at;
        if(a){
            Tables t=*a;adjustAudio(t,mvhd,v.tkhd);
            at=t.track(boxes("stbl",t.stsd,t.stts,t.stsc,t.stsz,offsets(t,false,base,wide),t.sgpd,t.sbgp));
        }
        return boxes("moov",mvhd,vt,at,comment());
    }
    // Visit only changed bytes and bounded file slices, never buffer the entire movie.
    template<class Fn>void payload(Fn emit,const Progress& progress,double low,double high)const{
        L done=0;
        auto send=[&](const B& b){
            emit(b,done);done+=b.size();
            check(progress,low+(high-low)*double(done)/data);
        };
        auto copy=[&](L l,L r){while(l<r){size_t n=std::min<L>(1<<20,r-l);send(m.read(l,n));l+=n;}};
        for(Span s:m.chunks){
            if(start>=s.lo&&start<s.hi){
                copy(s.lo,start);send(first);copy(start+v.sizeAt(0),s.hi);
            }else copy(s.lo,s.hi);
        }
        send(pad);require(done==data,"Incorrect media size");
    }
    Stats validate(const std::string& path,const Progress& progress,double low)const{
        Movie dst(path);Tables f(dst.video,true);
        require(dst.chunks.size()==1&&dst.dataSize==data&&dst.moovPos==40&&dst.read(0,40)==header()&&
                dst.udta==comment(),"Bad final layout");
        L base=dst.chunks[0].lo,padding=base+data-pad.size();
        require(dst.size==base+data&&f.count==v.count+extra&&f.chunkCount==v.chunkCount+extra&&
                f.mdhd==v.mdhd&&f.tkhd==v.tkhd&&f.edts==v.edts&&f.stss==v.stss&&
                f.stts==box("stts",words({0,2,v.count,delta,extra,delta})),"Timing or frame count changed");
        require(f.sizeAt(0)==first.size(),"Wrong leading sample");
        L bytes=first.size();
        for(U i=1;i<v.count;i++){require(f.sizeAt(i)==v.sizeAt(i),"Real frame size changed");bytes+=v.sizeAt(i);}
        require(f.stsd==videoDescription(v,bytes)&&child(f.stsd,"pasp",102,false).empty(),"Invalid AVC description");
        for(U i=0;i<v.chunkCount;i++)require(f.at(i)==locate(v.at(i),base),"Wrong video offset");
        for(U i=0;i<extra;i++)require(f.sizeAt(i+v.count)==8&&f.at(i+v.chunkCount)==padding,"Invalid padding samples");
        f.validateChunks(dst);
        require((a!=nullptr)==!dst.audio.empty(),"Audio presence changed");
        if(a){
            Tables t(dst.audio,false);t.validateChunks(dst);
            require(t.stsz==a->stsz&&t.stsc==a->stsc&&t.chunkCount==a->chunkCount&&t.edts==a->edts,"Audio samples changed");
            for(U i=0;i<t.chunkCount;i++)require(t.at(i)==locate(a->at(i),base),"Wrong audio offset");
        }
        payload([&](const B& block,L p){require(dst.read(base+p,block.size())==block,"Media bytes changed");},progress,low,1);
        return {v.count,f.count,a?a->count:0,dst.size,double(v.duration)/v.scale};
    }
};
}
Stats transform(const std::string& input,const std::string& output,const Progress& cb){
    check(cb,0);Prepared p(input);
    B head=header(),mdat;
    if(p.data+8<=UINT32_MAX)mdat=words({u(p.data+8),0x6d646174});
    else mdat=words({1,0x6d646174,U((p.data+16)>>32),U(p.data+16)});
    bool wide=p.data>UINT32_MAX;
    L base=0;
    for(;;){
        base=head.size()+p.rebuild(0,wide).size()+mdat.size();
        if(!wide&&base+p.data>UINT32_MAX){wide=true;continue;}break;
    }
    B moov=p.rebuild(base,wide);
    require(head.size()+moov.size()+mdat.size()==base,"Unstable MP4 header size");
    check(cb,0.04);
    int descriptor=open(output.c_str(),O_WRONLY|O_CREAT|O_EXCL,0600);
    require(descriptor>=0,"Cannot create new file");
    FILE *f=fdopen(descriptor,"wb");
    if(!f){close(descriptor);unlink(output.c_str());throw std::runtime_error("Cannot write media");}
    try {
        auto write=[&](const B& b){require(fwrite(b.data(),1,b.size(),f)==b.size(),"Not enough space");};
        write(head);write(moov);write(mdat);
        p.payload([&](const B& b,L){write(b);},cb,0.04,0.58);
        int result=fclose(f);f=nullptr;require(result==0,"Could not finish MP4");
        return p.validate(output,cb,0.58);
    }catch(...){
        if(f)fclose(f);
        unlink(output.c_str());throw;
    }
}
Stats verify(const std::string& input,const std::string& output,const Progress& cb){
    return Prepared(input).validate(output,cb,0);
}
}
