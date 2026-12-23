// An open box with a lip 6 mm inward all round: every side needs fins that point at its own wall.
fillet.primitive({name:"Box",kind:"box",dimensions:{width:50,depth:50,height:25},at:[0,0,0]});
fillet.primitive({name:"Inside",kind:"box",dimensions:{width:46,depth:46,height:20.5},at:[0,0,2],operation:"cut",targets:"Box"});
fillet.primitive({name:"Opening",kind:"box",dimensions:{width:34,depth:34,height:10},at:[0,0,20],operation:"cut",targets:"Box"});

if (args[0] === "fins") fillet.supports({ name: "Supports" });
