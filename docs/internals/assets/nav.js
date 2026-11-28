/* Shared sidebar + on-page TOC. Works from file:// (no fetch). Edit PAGES to add a page. */
(function(){
var PAGES=[
 {g:"Start",t:"Home & coverage",f:"index.html"},
 {g:"Start",t:"Architecture overview",f:"overview.html"},
 {g:"Start",t:"Relay & infrastructure",f:"infrastructure.html"},
 {g:"Start",t:"Ports, flows & exports",f:"ports-flows.html"},
 {g:"Start",t:"Reference: CLI, files, ports",f:"reference.html"},
 {g:"Buzz",t:"Identity, keys & auth",f:"buzz-auth.html"},
 {g:"Buzz",t:"Agents, rooms, context & usage",f:"buzz-agents.html"},
 {g:"Buzz agent types",t:"Claude Code",f:"agent-claude-code.html"},
 {g:"Buzz agent types",t:"Codex",f:"agent-codex.html"},
 {g:"Buzz agent types",t:"Goose",f:"agent-goose.html"},
 {g:"Buzz agent types",t:"Pi",f:"agent-pi.html"},
 {g:"OpenClaw",t:"What it is & can do",f:"openclaw.html"},
 {g:"OpenClaw",t:"Container, mounts & network",f:"openclaw-containment.html"},
 {g:"OpenClaw",t:"Files, access & lifecycle",f:"openclaw-operations.html"},
 {g:"Memory",t:"GBrain",f:"gbrain.html"},
 {g:"Visibility",t:"Tracing, tokens & agent-to-agent",f:"observability.html"},
 {g:"Visibility",t:"Jaeger: what it gives you",f:"jaeger.html"},
 {g:"Use it",t:"Setup & example teams",f:"setup-examples.html"},
 {g:"Use it",t:"Example catalog (curated)",f:"examples.html"},
 {g:"Use it",t:"What remains & roadmap",f:"remaining.html"}
];
window.HIVEYARD_PAGES=PAGES;
var here=(location.pathname.split("/").pop()||"index.html");
var side=document.createElement("nav");side.id="side";
var h='<div class="brand"><a href="index.html">Hiveyard technical docs</a><small>internal technical docs</small></div>',last="";
PAGES.forEach(function(p){
  if(p.g!==last){h+='<div class="grp">'+p.g+'</div>';last=p.g;}
  h+='<a class="pg'+(p.f===here?' cur':'')+'" href="'+p.f+'">'+p.t+'</a>';
  if(p.f===here)h+='<div class="toc" id="toc"></div>';
});
side.innerHTML=h;
document.body.insertBefore(side,document.body.firstChild);
function slug(s){return s.toLowerCase().replace(/[^a-z0-9]+/g,"-").replace(/^-|-$/g,"");}
var toc=document.getElementById("toc");
if(toc){
  document.querySelectorAll("main h2, main h3").forEach(function(e){
    if(!e.id)e.id=slug(e.textContent);
    var a=document.createElement("a");a.href="#"+e.id;a.textContent=e.textContent;
    if(e.tagName==="H3")a.className="h3";toc.appendChild(a);
  });
}
var i=PAGES.findIndex(function(p){return p.f===here;});
var m=document.querySelector("main");
if(m&&i>=0){
  var d=document.createElement("div");d.className="pn";
  d.innerHTML=(i>0?'<a href="'+PAGES[i-1].f+'">&larr; '+PAGES[i-1].t+'</a>':'<span></span>')+(i<PAGES.length-1?'<a href="'+PAGES[i+1].f+'">'+PAGES[i+1].t+' &rarr;</a>':'<span></span>');
  m.appendChild(d);
}
})();
