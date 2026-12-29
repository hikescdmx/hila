const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path'),vm=require('node:vm');
const html=fs.readFileSync(path.join(__dirname,'../manager.html'),'utf8');const source=html.slice(html.indexOf('function attendanceModel(d){'),html.indexOf('function attendanceCard('));const model=vm.runInNewContext(source+';attendanceModel');
const trip=(id,nombre)=>({id,nombre,fecha:'2027-04-02'}),person=(numero,estado='pendiente',cancelled=[])=>({numero,estado,salidas_canceladas:cancelled}),base={ambiente:'prueba',estado_reserva:'pagada',cancelacion_por_experiencia_qa:true,salidas:[trip('a','Vía ferrata'),trip('b','Nevado')],participantes:[person(1),person(2,'completado')],casos:[]};
const c=(estado,aplicado_en)=>({estado:'pendiente_revision',solicitud:{salidas:['a'],numeros:[1]},reembolso:estado?{estado,aplicado_en}:null});
let d=model(base);assert.deepEqual(Array.from(d.rows[0].cells),['active','active']);assert.equal(d.active,4);assert.equal(d.activePeople,2);
d=model({...base,participantes:[person(1,'pendiente',['a']),person(2)],casos:[c('confirmado','fecha')]});assert.deepEqual(Array.from(d.rows[0].cells),['cancelled','active']);assert.deepEqual(Array.from(d.byTrip),[1,2]);assert.equal(d.active,3);assert.equal(d.activePeople,2);assert.equal(d.cancelled,1);
d=model({...base,participantes:[person(1,'cancelado',['a','b']),person(2)]});assert.equal(d.activePeople,1);assert.equal(d.active,2);
d=model({...base,estado_reserva:'reembolsada'});assert.equal(d.active,0);assert.equal(d.cancelled,4);
d=model({...base,casos:[c(null,null)]});assert.equal(d.rows[0].cells[0],'review');assert.equal(d.active,4);
d=model({...base,casos:[c('confirmado',null)]});assert.equal(d.rows[0].cells[0],'releasing');assert.equal(d.active,4);
d=model({...base,salidas:[trip('a','Mismo nombre'),trip('b','Mismo nombre')],participantes:[person(1,'pendiente',['b']),person(2)]});assert.deepEqual(Array.from(d.byTrip),[2,1]);
assert.throws(()=>model({...base,participantes:[{numero:1,estado:'pendiente'}]}),/verificar/);
assert.throws(()=>model({...base,salidas:[trip('a','Uno'),trip('a','Otro')]}),/válida/);
assert.throws(()=>model({...base,ambiente:'real'}),/disponible/);
console.log('PASS: 10 casos de asistencia, incluyendo cancelación parcial, total, revisión, recuperación pendiente y salidas con nombres iguales');

const cardSource=html.slice(html.indexOf('function attendanceCard('),html.indexOf('const attendanceRequests='));
class Node {
 constructor(tag,cls,txt){this.tag=tag;this.cls=cls||'';this.text=txt===undefined?'':String(txt);this.children=[];this.attrs={};}
 append(...children){this.children.push(...children);}
 setAttribute(k,v){this.attrs[k]=v;}
 addEventListener(k,v){this[k]=v;}
 get content(){return this.text+this.children.map(c=>c.content).join('');}
}
const draw=vm.runInNewContext(source+cardSource+';attendanceCard',{el:(...x)=>new Node(...x),mxDate:x=>x,userIcon:()=>new Node('svg','hila-user-icon'),lockIcon:()=>new Node('svg','hila-user-icon'),open:()=>{}});
const tree=draw({...base,participantes:[person(1,'pendiente',['a']),person(2)],casos:[c('confirmado','fecha')]});
const flatten=n=>[n,...n.children.flatMap(flatten)];
const nodes=flatten(tree),cells=nodes.filter(n=>n.cls.startsWith('att-cell '));
assert.deepEqual(cells.map(n=>n.cls),['att-cell cancelled','att-cell registration','att-cell registration','att-cell registration']);
assert.ok(tree.content.includes('1 de 2 activos'));assert.ok(tree.content.includes('2 de 2 activos'));
assert.ok(nodes.some(n=>n.tag==='table'&&n.attrs['aria-label']==='Asistencia por experiencia'));
console.log('PASS: matriz renderizada con estados, totales por salida y etiqueta accesible');

const named=draw({...base,participantes:[
 {...person(1,'completado',['a']),id:'p1',nombre_completo:'Persona de prueba Uno',registro_completo:true,ficha_disponible:true},
 {...person(2),id:'p2',nombre_completo:null,registro_completo:false,ficha_disponible:false}],casos:[c('confirmado','fecha')]});
const ns=flatten(named),buttons=ns.filter(n=>n.cls==='att-ficha');assert.equal(buttons.length,2);assert.equal(buttons[0].disabled,false);assert.equal(buttons[1].disabled,true);assert.equal(typeof buttons[0].click,'function');assert.equal(buttons[1].click,undefined);
assert.ok(named.content.includes('Persona de prueba Uno'));assert.ok(named.content.includes('Participante 2'));assert.ok(named.content.includes('Pend. registro'));
const full=draw({...base,estado_reserva:'reembolsada',participantes:[{...person(1,'completado'),id:'p1',ficha_disponible:true},person(2)]});
assert.ok(flatten(full).filter(n=>n.cls==='att-ficha').every(n=>n.disabled));
const revoked=draw({...base,participantes:[{...person(1,'completado'),id:'p1',ficha_disponible:false},person(2)]});
assert.ok(flatten(revoked).filter(n=>n.cls==='att-ficha').every(n=>n.disabled));
console.log('PASS: nombres, estados de registro y fichas habilitadas/bloqueadas en asistencia');
