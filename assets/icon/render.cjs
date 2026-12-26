// Run from the repo root with sharp installed. The layered source is assets/icon.svg.
const sharp=require('sharp')
for(const s of [16,32,64,128,256,512,1024]){
 const p='App/Assets.xcassets/AppIcon.appiconset/icon_'+s+'.png'
 sharp('assets/icon.svg',{density:144}).resize(s).png().toFile(p).then(()=>{
 const copy=q=>require('fs').copyFileSync(p,q)
 if(s===256)copy('site/img/icon.png')
 if(s<=32)copy('site/img/favicon-'+s+'.png')
 })
}
