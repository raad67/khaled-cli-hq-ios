"""Inspect the actual device bundle and executable without executing it."""
import struct, plistlib, zipfile, hashlib, sys, pathlib, stat
file=pathlib.Path(sys.argv[1])
with zipfile.ZipFile(file) as z:
    assert z.testzip() is None
    base="Payload/KhaledHQ.app/"
    info=plistlib.loads(z.read(base+"Info.plist"))
    assert info["CFBundleSupportedPlatforms"]==["iPhoneOS"]
    assert info["UIDeviceFamily"]==[1,2]
    assert info["CFBundleShortVersionString"]=="1.0.1" and info["CFBundleVersion"]=="2"
    assert info["CFBundlePackageType"]=="APPL"
    assert info["MinimumOSVersion"]=="16.0"
    scene=info["UIApplicationSceneManifest"]["UISceneConfigurations"]["UIWindowSceneSessionRoleApplication"][0]
    assert scene["UISceneDelegateClassName"]=="HQScene"
    name=base+info["CFBundleExecutable"]
    assert stat.S_IMODE(z.getinfo(name).external_attr>>16)&0o111
    data=z.read(name)
    magic,cpu,sub,ft,ncmd,nbytes,flags,res=struct.unpack_from("<8I",data)
    assert magic==0xfeedfacf and cpu==0x100000c and ft==2 and flags&0x200000
    cmds=[];libs=[];p=32
    for i in range(ncmd):
        c,size=struct.unpack_from("<II",data,p)
        assert size>=8 and p+size<=len(data)
        cmds.append(c)
        if c==0x32:
            platform,minimum,sdk=struct.unpack_from("<III",data,p+8)
            assert platform==2 and minimum==(16<<16)
            print("iOS arm64  min 16.0  SDK",sdk>>16,(sdk>>8)&255)
        if c in (0xc,0x80000018,0x8000001f):
            path=p+struct.unpack_from("<I",data,p+8)[0]
            lib=data[path:p+size].split(b"\0")[0].decode()
            assert lib.startswith(("/System/Library/Frameworks/","/usr/lib/")),lib
            libs.append(lib.split("/")[-1])
        p+=size
    assert p==32+nbytes and 0x32 in cmds and 0x80000028 in cmds
    assert {"AVFoundation","UIKit","CoreImage","PhotosUI","Accelerate"}<=set(libs)
    for needle in (b"HQScene",b"HQViewController",b"HQDelegate",b"appendPixelBuffer:withPresentationTime:",b"TK8vY5VqBA6hUlo1yuGvNA"):
        assert needle in data,needle
    assert b"--test-video" not in data
    for license in ("Khaled-LICENSE.txt","TikTokQuality-LICENSE.txt"):
        assert b"MIT License" in z.read(base+license)
    assert z.read(base+"Test.mov")[4:8]==b"ftyp"
    for suffix,size in (("60x60@2x",120),("60x60@3x",180),("76x76@2x",152),("83.5x83.5@2x",167)):
        icon=z.read(base+"AppIcon"+suffix+".png")
        assert struct.unpack_from(">II",icon,16)==(size,size)
    print("iPhone + iPad, icons, MOV, licences, executable and dynamic library paths passed")
print(file.name,file.stat().st_size,hashlib.sha256(file.read_bytes()).hexdigest())
