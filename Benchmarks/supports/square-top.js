// A square top of 44 mm with round corners on a 12 mm post, 20 mm up, like a small table.
fillet.primitive({name:"Post",kind:"cylinder",dimensions:{diameter:12,height:22},at:[0,0,0]});
fillet.primitive({name:"Top",kind:"box",dimensions:{width:44,depth:44,height:4},at:[0,0,20]});
fillet.fillet({name:"Corners",body:"Top",radius:5,edges:{type:"line",parallel_to:[0,0,1]}});
fillet.combine({name:"One",target:"Top",tools:"Post"});

if (args[0] === "fins") fillet.supports({ name: "Supports" });
