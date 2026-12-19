const {createCanvas,loadImage}=require('../build/asuka-os2-v29/node_modules/@napi-rs/canvas');
const fs=require('fs');
(async()=>{
  const icons=JSON.parse(fs.readFileSync(0,'utf8'));
  for(let i=0;i<6;i++){
    const canvas=createCanvas(18,18),g=canvas.getContext('2d');
    if(i<4){
      const im=await loadImage(Buffer.from(icons[i],'base64'));
      g.imageSmoothingQuality='high';
      g.drawImage(im,0,0,18,18);
    }else{
      if(i===5){g.translate(18,0);g.scale(-1,1);}
      g.fillStyle='#48ffa0';g.beginPath();
      for(const [x,y] of [[0,9],[8,2],[8,6],[17,6],[17,12],[8,12],[8,16]])g.lineTo(x,y);
      g.closePath();g.fill();
    }
    console.log(canvas.toBuffer('image/png').toString('base64'));
  }
})().catch(e=>{console.error(e);process.exit(1)});
