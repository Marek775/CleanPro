const {test} = require('node:test');
const assert = require('node:assert/strict');
const {minor,importRows,csv} = require('../drop-admin-finance');
const header = 'reference;date;kind;gross;vat;certainty;description;order_id;campaign';
const parse = body=>importRows(header+'\r\n'+body,()=> 'fixture-id','2026-12-01');

test('converts typed decimal PLN to exact grosze and preserves missing VAT',()=>{
 assert.equal(minor('123,05'),12305);
 assert.equal(minor('0.01'),1);
 assert.equal(minor('0'),0);
 assert.equal(minor('',true),null);
 assert.throws(()=>minor(''));
 assert.throws(()=>minor('1e3'));
 assert.throws(()=>minor('10.005'));
});

test('parses quoted Polish CSV without losing embedded delimiters and line breaks',()=>{
 const rows=importRows('\uFEFF'+header+'\r\nINV-101;2026-11-30;advertising;123,00;23,00;actual;"Za ""zasięg"";\r\nlistopad";;Test',()=> 'uuid','2026-12-01');
 assert.deepEqual(rows,[{id:'uuid',external_ref:'INV-101',incurred_on:'2026-11-30',kind:'advertising',
  gross_grosz:12300,vat_grosz:2300,certainty:'actual',description:'Za "zasięg";\r\nlistopad',order_id:null,campaign:'Test'}]);
});

test('requires a stable reference, explicit VAT and a valid accounting scope',()=>{
 const row='INV-101;2026-11-30;packaging;123,00;23,00;actual;Karton;;';
 assert.throws(()=>parse(row+'\n'+row));
 assert.throws(()=>parse(row.replace('23,00','')));
 assert.throws(()=>parse(row.replace(';23,00;',';124,00;')));
 assert.throws(()=>parse(row.replace('2026-11-30','2026-12-02')));
 assert.throws(()=>parse(row.replace('Karton','"Karton')));
 assert.throws(()=>parse(row.replace('packaging','receipt')));
});

test('records accounting-only cash entries without a VAT field',()=>{
 const order='f53469f7-b469-4e8d-91d7-19475f6ca7ac';
 const [row]=parse('RCPT-100;2026-11-30;receipt;123,00;;actual;Wpływ;'+order+';');
 assert.equal(row.vat_grosz,null);
 assert.equal(row.order_id,order);
 assert.equal(row.gross_grosz,12300);
});

test('escapes spreadsheet formula payloads while retaining real negative numbers',()=>{
 assert.equal(csv([['=HYPERLINK("https://example.invalid")','  +42','\tCMD','A;B',-4.25,null]]),
  '\uFEFF"\'=HYPERLINK(""https://example.invalid"")";"\'  +42";"\'\tCMD";"A;B";-4,25;""');
});
