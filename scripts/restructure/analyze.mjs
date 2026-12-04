import fs from 'node:fs'; import path from 'node:path';
const root = path.resolve(import.meta.dirname, '../../apps/machine');
const walk = d => fs.readdirSync(d,{withFileTypes:true}).flatMap(e=>e.isDirectory()?walk(path.join(d,e.name)):e.name.endsWith('.ts')?[path.join(d,e.name)]:[]);
export const files = walk(path.join(root,'src')).map(f=>path.relative(root,f));
const set = new Set(files);
export function parseTax(){
  const lines = fs.readFileSync(path.join(import.meta.dirname,'taxonomy.txt'),'utf8').split('\n'); let feat; const m={};
  for(const l of lines){ let x; if((x=l.match(/^\d+ (\w+)$/))||(x=l.match(/^(shared)$/))){feat=x[1];continue;}
    if((x=l.match(/^(d|a|s): (.*)$/))){ const dir={d:'src/domain/',a:'src/application/',s:'src/application/stages/'}[x[1]];
      for(const n of x[2].split(',').map(s=>s.trim())){ const k=dir+n+'.ts'; if(m[k]) console.error('dup',k); m[k]={feature:feat,layer:x[1]}; } } }
  return m; }
export function imports(f){
  const src = fs.readFileSync(path.join(root,f),'utf8'); const out=new Set();
  const re=/(?:from|import|mock|require|importActual|importOriginal)\s*\(?\s*['"](\.[^'"]*)['"]/g; let m;
  while((m=re.exec(src))){ let p=path.posix.normalize(path.posix.join(path.posix.dirname(f),m[1]));
    const c=[p.replace(/\.js$/,'.ts'),p+'.ts',p+'/index.ts',p.replace(/\.js$/,'')+'/index.ts'];
    const hit=c.find(x=>set.has(x)); if(hit) out.add(hit); else out.add('?'+p); }
  return [...out]; }
export const isTest = f=>/\.test\.ts$/.test(f);
export const rawImports = f=>imports(f);
