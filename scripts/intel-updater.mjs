// BB Intel updater: only releases signed by the repository's pinned Ed25519 key.
import { createHash, createPublicKey, randomBytes, verify } from "node:crypto";
import { createWriteStream } from "node:fs";
import { access, chmod, copyFile, lstat, mkdir, mkdtemp, readFile, realpath, rm, stat, writeFile } from "node:fs/promises";
import { constants } from "node:fs";
import { execFile, spawn } from "node:child_process";
import { promisify } from "node:util";
import { basename, dirname, join } from "node:path";
import { homedir } from "node:os";
import { Readable, Transform } from "node:stream";
import { pipeline } from "node:stream/promises";

const exec = promisify(execFile);
const base = "https://github.com/themaddoxed/bb-intel-rebuild/releases/download/";
const versionRE = /^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$/;
const maxBytes = 1024 * 1024 * 1024;
export function newer(candidate, current) {
  if (!versionRE.test(candidate) || !versionRE.test(current)) return false;
  const a = candidate.split(".").map(BigInt), b = current.split(".").map(BigInt);
  for (let i=0;i<3;i++) if(a[i]!==b[i]) return a[i]>b[i];
  return false;
}
export function validateManifest(raw, signature, publicPem, version, current) {
  if (!newer(version,current) || raw.length>16384 || signature.length!==64) throw Error("Invalid update metadata");
  const key=createPublicKey(publicPem);
  if(key.asymmetricKeyType!=="ed25519" || !verify(null,raw,key,signature)) throw Error("Invalid Intel release signature");
  const m=JSON.parse(raw.toString("utf8"));
  if(m.schema!==1 || m.version!==version || m.platform!=="darwin" || m.arch!=="x64" ||
     m.asset!==`bb-${version}-x64.dmg` || !/^[a-f0-9]{64}$/.test(m.sha256) ||
     !Number.isSafeInteger(m.size) || m.size<1 || m.size>maxBytes) throw Error("Invalid signed update manifest");
  return m;
}
async function response(url, signal) {
  const r=await fetch(url,{redirect:"follow",signal});
  if(!r.ok || !r.body || !r.url.startsWith("https://")) throw Error("Intel update HTTP error: "+r.status);
  return r;
}
async function small(url, limit) {
  const r=await response(url,AbortSignal.timeout(20000));
  const chunks=[]; let n=0;
  for await(const chunk of r.body){n+=chunk.length;if(n>limit)throw Error("Update metadata too large");chunks.push(Buffer.from(chunk))}
  return Buffer.concat(chunks);
}
async function download(url,path,manifest) {
  const r=await response(url,AbortSignal.timeout(20*60*1000));
  let bytes=0; const hash=createHash("sha256");
  await pipeline(Readable.fromWeb(r.body),new Transform({transform(c,_e,cb){
    bytes+=c.length;if(bytes>manifest.size){cb(Error("Update exceeds signed size"));return}
    hash.update(c);cb(null,c);
  }}),createWriteStream(path,{flags:"wx",mode:0o600}));
  if(bytes!==manifest.size || hash.digest("hex")!==manifest.sha256)throw Error("Update digest/size mismatch");
}
export function createIntelUpdater({app, logger, onChange}) {
  let ready=null, busy=false, tried=null, closing=false;
  const eligible=app.isPackaged && process.platform==="darwin" && process.arch==="x64";
  const target=dirname(dirname(dirname(process.execPath)));
  const parent=dirname(target);
  const publicKey=join(process.resourcesPath??"","bb-intel-update-public.pem");
  const helper=join(process.resourcesPath??"","bb-intel-install");
  const failedPath=()=>join(app.getPath("userData"),"intel-update-failed.json");
  return {
    get ready(){return ready},
    get busy(){return busy},
    async consider(version,current) {
      if(!eligible || closing || busy || ready || tried===version || !version || !newer(version,current))return;
      tried=version;
      let pem;
      try {pem=await readFile(publicKey);await access(helper,constants.X_OK)}catch{return} // unsigned/manual channel
      if(basename(target)!=="bb.app"|| !["/Applications",join(homedir(),"Applications")].includes(parent))return;
      let txn=null,mounted=false,mount=null,retain=false;
      busy=true;onChange();
      try{
        if(await realpath(target)!==target || !(await lstat(target)).isDirectory())throw Error("Install location is not a real app directory");
        await access(parent,constants.W_OK|constants.X_OK);
        try{if(JSON.parse(await readFile(failedPath(),"utf8")).version===version)throw Error("This version previously failed; skipping")}catch(e){if(e.code!=="ENOENT")throw e}
        const url=base+`intel-v${version}-r2/`;
        const raw=await small(url+"intel-update.json",16384);
        const sig=await small(url+"intel-update.sig",64);
        const m=validateManifest(raw,sig,pem,version,current);
        txn=await mkdtemp(join(parent,".bb-intel-update-"));await chmod(txn,0o700);
        const dmg=join(txn,"update.dmg");mount=join(txn,"mount");
        await download(url+m.asset,dmg,m);
        await exec("/usr/bin/hdiutil",["verify",dmg],{timeout:120000});
        await mkdir(mount,{mode:0o700});
        await exec("/usr/bin/hdiutil",["attach","-readonly","-nobrowse","-mountpoint",mount,dmg],{timeout:120000});
        mounted=true;
        const candidate=join(mount,"bb.app");
        if(!(await lstat(candidate)).isDirectory()||await realpath(candidate)!==candidate)throw Error("Invalid mounted application");
        const plist=join(candidate,"Contents","Info.plist");
        const get=async k=>(await exec("/usr/libexec/PlistBuddy",["-c","Print :"+k,plist])).stdout.trim();
        if(await get("CFBundleIdentifier")!=="dev.bb.desktop" || await get("CFBundleShortVersionString")!==version ||
           (await exec("/usr/bin/lipo",["-archs",join(candidate,"Contents","MacOS","bb")])).stdout.trim()!=="x86_64")throw Error("Wrong application/version/architecture");
        await exec("/usr/bin/ditto",[candidate,join(txn,"candidate.app")],{timeout:180000});
        await exec("/usr/bin/hdiutil",["detach",mount],{timeout:60000});mounted=false;
        await rm(dmg,{force:true});
        await copyFile(helper,join(txn,"install"));await chmod(join(txn,"install"),0o700);
        const token=randomBytes(32).toString("hex");
        await writeFile(join(txn,"transaction.json"),JSON.stringify({target,version,oldPid:process.pid,token,failedPath:failedPath()}),{flag:"wx",mode:0o600});
        if(closing)throw Error("App is closing");
        ready={dir:txn,version};retain=true;
        logger.info("Verified Intel update staged: "+version);
      }catch(e){logger.warn("Intel update unavailable: "+String(e))}
      finally{
        if(mounted&&mount){try{await exec("/usr/bin/hdiutil",["detach",mount],{timeout:60000});mounted=false}catch(e){logger.warn("Intel DMG remains mounted; retaining staging directory: "+String(e))}}
        if(txn&&!retain&&!mounted)await rm(txn,{recursive:true,force:true}).catch(()=>{});
        busy=false;onChange();
      }
    },
    async installOnQuit(){
      closing=true;
      if(!ready)return;
      const item=ready;ready=null;
      // The independent helper waits until this exact app process exits.
      const log=await import("node:fs/promises").then(fs=>fs.open(join(item.dir,"installer.log"),"a",0o600));
      try{
        const child=spawn(join(item.dir,"install"),[item.dir],{detached:true,stdio:["ignore",log.fd,log.fd]});
        await new Promise((resolve,reject)=>{child.once("spawn",resolve);child.once("error",reject)});
        child.unref();
      }finally{await log.close()}
    },
  };
}
// Called only once the app has loaded the BB workspace. The marker is scoped to
// the transaction belonging to this exact installed application.
export async function markIntelHealthy(currentVersion){
  const arg=process.argv.find(x=>x.startsWith("--bb-intel-health="));
  const token=process.argv.find(x=>x.startsWith("--bb-intel-token="))?.slice(17);
  if(!arg||!token||!/^[a-f0-9]{64}$/.test(token))return;
  const dir=arg.slice(18),target=dirname(dirname(dirname(process.execPath)));
  if(dirname(dir)!==dirname(target)||!basename(dir).startsWith(".bb-intel-update-")||await realpath(dir)!==dir)return;
  const tx=JSON.parse(await readFile(join(dir,"transaction.json"),"utf8"));
  if(tx.target!==target||tx.version!==currentVersion||tx.token!==token)return;
  await writeFile(join(dir,"healthy.json"),JSON.stringify({token,version:currentVersion,pid:process.pid}),{flag:"wx",mode:0o600});
}
