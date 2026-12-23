// A lid printed top up: a ceiling of 85 × 55 mm in a rim, and four bosses of 8 mm that hang from it.
fillet.primitive({name:"Lid",kind:"box",dimensions:{width:90,depth:60,height:14},at:[0,0,0]});
fillet.primitive({name:"Hollow",kind:"box",dimensions:{width:85,depth:55,height:11.6},at:[0,0,0],operation:"cut",targets:"Lid"});
for(const [x,y] of [[-37,-22],[37,-22],[-37,22],[37,22]]) {fillet.primitive({name:`B${x}${y}`,kind:"cylinder",dimensions:{diameter:8,height:9},at:[x,y,4],operation:"join",targets:"Lid"});
 fillet.primitive({name:`H${x}${y}`,kind:"cylinder",dimensions:{diameter:3,height:6},at:[x,y,4],operation:"cut",targets:"Lid"});}

if (args[0] === "fins") fillet.supports({ name: "Supports" });
