// A wheel of 44 mm on a 14 mm hub, 8 mm up: round all round, so the slicer may bridge it any way.
fillet.primitive({name:"Knob",kind:"cylinder",dimensions:{diameter:14,height:20},at:[0,0,0]});
fillet.primitive({name:"Wheel",kind:"cylinder",dimensions:{diameter:44,height:6},at:[0,0,8],operation:"join",targets:"Knob"});

if (args[0] === "fins") fillet.supports({ name: "Supports" });
