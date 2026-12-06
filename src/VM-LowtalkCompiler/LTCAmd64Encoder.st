Object subclass: #LTCAmd64Encoder
	instanceVariableNames: 'mFn irFn blocks abi buf relocs items flagsLive'
	classVariableNames: ''
	package: 'VM-LowtalkCompiler'!

LTCAmd64Encoder comment: 'I encode register-allocated x86-64 Machine IR (LTCAmd64Lower, LTCAmd64RegAlloc) into machine code: two-address copies, shortest immediate and displacement forms, XOR zeroing where the flags are dead, fallthrough and empty-block jump threading, and rel8/rel32 branch relaxation. Relocations are {offset. symbol. kind. addend} with kind #pc32 #plt32 #gotpcrelx #abs32 #abs32s #abs64 (LTCElfWriter).'!

!LTCAmd64Encoder class methodsFor: 'encoding'!
encodeFunction: anLTCMFunction abi: anABI
	^self new encodeFunction: anLTCMFunction abi: anABI
! !

!LTCAmd64Encoder methodsFor: 'encoding'!
encodeFunction: anLTCMFunction abi: anABI
	| code jtData |
	mFn := anLTCMFunction.
	irFn := mFn irFunction.
	abi := anABI.
	blocks := mFn blocks.
	self forwardSpillSlots.
	self threadEmptyBranchBlocks.
	self placeColdBlocksNearUse.
	self removeFallthroughBranches.
	self computeFlagLiveness.
	self encodeItems.
	code := self layoutAndEmit.
	jtData := irFn jumpTables collect: [:jt |
		{self jumpTableSymbol: jt. jt targetBlocks collect: [:tb | tb codeOffset]}].
	^(LTCEncodedFunction
		name: (anABI mangleSymbol: irFn name)
		isStatic: (irFn isStatic and: [irFn isExport not])
		isExport: irFn isExport
		code: code
		relocations: relocs asArray
		jumpTables: jtData asArray)
			alignment: (blocks first execCount = 0 ifTrue: [1] ifFalse: [16]);
			yourself
!
jumpTableSymbol: jt
	^'L_.jt.' , irFn name , '.' , jt id printString
! !

!LTCAmd64Encoder methodsFor: 'branch cleanup'!
threadEmptyBranchBlocks
	"Retarget branches and jump table entries that land on a block holding only an unconditional branch."
	| forward resolve |
	forward := IdentityDictionary new.
	blocks do: [:b |
		(b instructions size = 1 and: [b instructions first op == #b and: [b instructions first aux ~~ b]]) ifTrue: [
			forward at: b put: b instructions first aux]].
	forward isEmpty ifTrue: [^self].
	resolve := [:b |
		| cur n |
		cur := b.
		n := 0.
		[(forward includesKey: cur) and: [n < 8]] whileTrue: [
			cur := forward at: cur.
			n := n + 1].
		cur].
	blocks do: [:b |
		b instructions do: [:inst |
			((inst op == #b or: [inst op == #bcond]) and: [inst aux isKindOf: LTCMBlock]) ifTrue: [
				inst aux: (resolve value: inst aux)]]].
	irFn jumpTables do: [:jt |
		jt targetBlocks: (jt targetBlocks collect: [:t | resolve value: t])]
!
forwardSpillSlots
	"Within a block, a reload of a stack slot whose value a register still holds becomes a register move (or nothing)."
	blocks do: [:blk |
		| slotReg out |
		slotReg := Dictionary new.
		out := OrderedCollection new: blk instructions size.
		blk instructions do: [:inst |
			| op mem keepInst |
			op := inst op.
			keepInst := true.
			mem := (inst aux isKindOf: LTCX86Mem) ifTrue: [inst aux] ifFalse: [nil].
			((op == #load or: [op == #loadX]) and: [mem notNil and: [mem rspBased and: [mem indexIdx = 0 and: [(op == #loadX or: [(LTCType byteSize: mem type) = 8])]]]]) ifTrue: [
				(slotReg at: {mem disp. op == #loadX} ifAbsent: [nil]) ifNotNil: [:r |
					| d |
					d := inst defs first.
					d physReg = r physReg
						ifTrue: [keepInst := false]
						ifFalse: [
							inst op: (op == #loadX ifTrue: [#fmov] ifFalse: [#mov]); uses: {r}; aux: (op == #loadX ifTrue: [#d] ifFalse: [#x]); imm: nil]]].
			keepInst ifTrue: [
				out add: inst.
				"Forget what this instruction overwrites."
				(inst clobbersCall or: [#(#fillWords #adjSP #push #pop) includes: op]) ifTrue: [slotReg removeAll].
				"Instructions that use r11 or xmm15 as an internal temporary."
				(#(#cvtu64f #cvttf2u64 #setcc #subs #fadd #fsub #fmul #fdiv) includes: op) ifTrue: [
					(slotReg keys select: [:k | #(11 47) includes: (slotReg at: k) physReg]) do: [:k | slotReg removeKey: k]].
				inst defs do: [:d |
					(slotReg keys select: [:k | (slotReg at: k) physReg = d physReg]) do: [:k | slotReg removeKey: k]].
				(mem notNil and: [(#(#load #loadX #lea) includes: op) not and: [inst op ~~ #mov]]) ifTrue: [
					"A write through any memory operand may hit a slot (stores, xchg, read-modify-write)."
					(mem rspBased and: [mem indexIdx = 0])
						ifTrue: [slotReg keys do: [:k | ((k first - mem disp) abs < 16) ifTrue: [slotReg removeKey: k]]]
						ifFalse: [(mem isStack or: [#(#store #storeImm #storeX #xchg #rmw #rmwImm) includes: op]) ifTrue: [
							mem isStack ifTrue: [slotReg removeAll]]]].
				"Remember slot contents after spill stores and reloads."
				((op == #store or: [op == #storeX]) and: [mem notNil and: [mem rspBased and: [mem indexIdx = 0 and: [(op == #storeX or: [(LTCType byteSize: mem type) = 8])]]]]) ifTrue: [
					slotReg at: {mem disp. op == #storeX} put: inst uses first].
				((op == #load or: [op == #loadX]) and: [mem notNil and: [mem rspBased and: [mem indexIdx = 0 and: [(op == #loadX or: [(LTCType byteSize: mem type) = 8])]]]]) ifTrue: [
					slotReg at: {mem disp. op == #loadX} put: inst defs first]]].
		blk instructions: out]
!
endsUnconditionally: blk
	| op |
	blk instructions isEmpty ifTrue: [^false].
	op := blk instructions last op.
	^op == #b or: [op == #br or: [op == #ret or: [op == #brk]]]
!
placeColdBlocksNearUse
	"Cold blocks sit at the end of the function, so every branch to them and back is a long one. Move each small cold block to the first place after its hot predecessor where the hot path jumps away anyway: the hot path keeps falling through, and the branches become short."
	| hot cold clusters placed result maxInsts |
	maxInsts := 12.
	(blocks anySatisfy: [:b | b isCold]) ifFalse: [^self].
	"Make every fallthrough explicit so blocks can move."
	1 to: blocks size - 1 do: [:i |
		| b |
		b := blocks at: i.
		(self endsUnconditionally: b) ifFalse: [
			b addInst: (LTCMInst op: #b defs: #() uses: #() imm: nil aux: (blocks at: i + 1))]].
	mFn rebuildCFGEdges.
	hot := blocks reject: [:b | b isCold and: [b ~~ blocks first]].
	cold := blocks select: [:b | b isCold and: [b ~~ blocks first]].
	clusters := IdentityDictionary new.
	placed := IdentityDictionary new.
	hot doWithIndex: [:b :i | placed at: b put: i].
	[| progress |
	progress := false.
	cold do: [:c |
		((placed includesKey: c) not and: [c instructions size <= maxInsts]) ifTrue: [
			| anchor |
			anchor := nil.
			c predecessors do: [:p |
				(placed at: p ifAbsent: [nil]) ifNotNil: [:pi |
					(anchor isNil or: [pi < anchor]) ifTrue: [anchor := pi]]].
			anchor notNil ifTrue: [
				| barrier |
				"The first hot block from the predecessor on whose jump does not lead to the next hot block."
				barrier := anchor.
				[barrier < hot size and: [
					| last |
					last := (hot at: barrier) instructions last.
					last op == #b and: [last aux == (hot at: barrier + 1)]]] whileTrue: [barrier := barrier + 1].
				(clusters at: barrier ifAbsentPut: [OrderedCollection new]) add: c.
				placed at: c put: barrier.
				progress := true]]].
	progress] whileTrue.
	result := OrderedCollection new: blocks size.
	hot doWithIndex: [:b :i |
		result add: b.
		(clusters at: i ifAbsent: [nil]) ifNotNil: [:cl | result addAll: cl]].
	cold do: [:c | (placed includesKey: c) ifFalse: [result add: c]].
	blocks removeAll: blocks copy.
	blocks addAll: result
!
removeFallthroughBranches
	"Drop jumps to the next block; turn 'jcc next; jmp T' into 'jncc T'."
	1 to: blocks size do: [:bi |
		| blk insts next |
		blk := blocks at: bi.
		next := bi < blocks size ifTrue: [blocks at: bi + 1] ifFalse: [nil].
		insts := blk instructions.
		(insts notEmpty and: [insts last op == #b and: [insts last aux == next]]) ifTrue: [
			insts removeLast].
		(insts size >= 2 and: [insts last op == #b and: [
			(insts at: insts size - 1) op == #bcond and: [(insts at: insts size - 1) aux == next]]]) ifTrue: [
			| jmp jcc |
			jmp := insts removeLast.
			jcc := insts last.
			jcc imm: (self invertCond: jcc imm); aux: jmp aux]]
!
invertCond: cc
	| pairs |
	pairs := #(#e #ne #l #ge #le #g #b #ae #be #a #o #no #s #ns #p #np #feq #fne).
	1 to: pairs size by: 2 do: [:i |
		(pairs at: i) == cc ifTrue: [^pairs at: i + 1].
		(pairs at: i + 1) == cc ifTrue: [^pairs at: i]].
	self error: 'unknown x86 condition: ' , cc printString
! !

!LTCAmd64Encoder methodsFor: 'flags'!
readsFlags: inst
	| op |
	op := inst op.
	^op == #bcond or: [op == #setcc or: [op == #cmov or: [op == #adcImm]]]
!
writesFlags: inst
	^(#(#mov #movImm #leaSym #lea #load #loadX #store #storeX #storeImm #fmov #fzero #setcc #cmov
		#zext8 #zext16 #sext8 #sext16 #sext32 #movqToX #movqFromX #xchg #push #pop #not #cqo
		#b #bcond #br #ret #brk #fsqrt #fandM #fxorM #fadd #fsub #fmul #fdiv #cvtsi2f #cvttf2si #cvtf2f #rdtsc #mfence
		#vcmpeq8 #vand #vmovemask8 #pshufd0 #keep #faluM) includes: inst op) not
!
computeFlagLiveness
	"flagsLive at an instruction: whether a later instruction of its block reads the flags it leaves."
	flagsLive := IdentityDictionary new.
	blocks do: [:blk |
		| live |
		live := false.
		blk instructions reverseDo: [:inst |
			live ifTrue: [flagsLive at: inst put: true].
			(self writesFlags: inst) ifTrue: [live := false].
			(self readsFlags: inst) ifTrue: [live := true]]]
!
flagsLiveAfter: inst
	^flagsLive includesKey: inst
! !

!LTCAmd64Encoder methodsFor: 'layout'!
encodeItems
	"items: per block, per instruction {bytes. relocs} or a branch {#branch. kind. cc. target. long}."
	items := blocks collect: [:blk |
		blk instructions collect: [:inst | self itemFor: inst]]
!
itemFor: inst
	(inst op == #b) ifTrue: [^{#branch. #jmp. nil. inst aux. false}].
	(inst op == #bcond) ifTrue: [^{#branch. #jcc. inst imm. inst aux. false}].
	buf := WriteStream on: (ByteArray new: 16).
	relocs := OrderedCollection new.
	self encodeInst: inst.
	^{buf contents. relocs asArray}
!
branchSize: item
	| kind long |
	kind := item at: 2.
	long := item at: 5.
	kind == #jmp ifTrue: [^long ifTrue: [5] ifFalse: [2]].
	(item at: 3) == #feq ifTrue: [^long ifTrue: [8] ifFalse: [4]].
	(item at: 3) == #fne ifTrue: [^long ifTrue: [12] ifFalse: [4]].
	^long ifTrue: [6] ifFalse: [2]
!
itemSize: item
	(item at: 1) == #branch ifTrue: [^self branchSize: item].
	^(item at: 1) size
!
layoutAndEmit
	| changed total out allRelocs |
	changed := true.
	[changed] whileTrue: [
		changed := false.
		total := 0.
		blocks doWithIndex: [:blk :bi |
			blk codeOffset: total.
			(items at: bi) do: [:it | total := total + (self itemSize: it)]].
		blocks doWithIndex: [:blk :bi |
			| off |
			off := blk codeOffset.
			(items at: bi) do: [:it |
				| sz |
				sz := self itemSize: it.
				((it at: 1) == #branch and: [(it at: 5) not]) ifTrue: [
					| dist |
					dist := (it at: 4) codeOffset - (off + sz).
					(dist < -128 or: [dist > 127]) ifTrue: [
						it at: 5 put: true.
						changed := true]].
				off := off + sz]]].
	out := WriteStream on: (ByteArray new: total).
	allRelocs := OrderedCollection new.
	blocks doWithIndex: [:blk :bi |
		(items at: bi) do: [:it |
			(it at: 1) == #branch
				ifTrue: [self emitBranch: it at: out position into: out]
				ifFalse: [
					| base |
					base := out position.
					(it at: 2) do: [:r | allRelocs add: {base + (r at: 1). r at: 2. r at: 3. r at: 4}].
					out nextPutAll: (it at: 1)]]].
	relocs := allRelocs.
	^out contents
!
emitBranch: it at: pos into: out
	| kind cc target long sz |
	kind := it at: 2.
	cc := it at: 3.
	target := (it at: 4) codeOffset.
	long := it at: 5.
	sz := self branchSize: it.
	kind == #jmp ifTrue: [
		long
			ifTrue: [out nextPut: 16rE9. self put32: target - (pos + 5) on: out]
			ifFalse: [out nextPut: 16rEB. out nextPut: ((target - (pos + 2)) bitAnd: 255)].
		^self].
	cc == #feq ifTrue: [
		"JP over the JE: unordered is not equal."
		out nextPut: 16r7A; nextPut: sz - 2.
		self emitJcc: 4 to: target from: pos + 2 long: long on: out.
		^self].
	cc == #fne ifTrue: [
		self emitJcc: 10 to: target from: pos long: long on: out.
		self emitJcc: 5 to: target from: pos + (sz // 2) long: long on: out.
		^self].
	self emitJcc: (self condCode: cc) to: target from: pos long: long on: out
!
emitJcc: ccNum to: target from: pos long: long on: out
	long
		ifTrue: [
			out nextPut: 16r0F; nextPut: 16r80 + ccNum.
			self put32: target - (pos + 6) on: out]
		ifFalse: [
			out nextPut: 16r70 + ccNum; nextPut: ((target - (pos + 2)) bitAnd: 255)]
!
put32: v on: aStream
	| u |
	u := v bitAnd: 16rFFFFFFFF.
	aStream nextPut: (u bitAnd: 255); nextPut: ((u bitShift: -8) bitAnd: 255); nextPut: ((u bitShift: -16) bitAnd: 255); nextPut: ((u bitShift: -24) bitAnd: 255)
!
condCode: cc
	| names |
	names := #(#o #no #b #ae #e #ne #be #a #s #ns #p #np #l #ge #le #g).
	1 to: names size do: [:i | (names at: i) == cc ifTrue: [^i - 1]].
	self error: 'unknown x86 condition: ' , cc printString
! !

!LTCAmd64Encoder methodsFor: 'emitting bytes'!
byte: b
	buf nextPut: (b bitAnd: 255)
!
imm8: v
	buf nextPut: (v bitAnd: 255)
!
imm16: v
	| u |
	u := v bitAnd: 16rFFFF.
	buf nextPut: (u bitAnd: 255); nextPut: (u bitShift: -8)
!
imm32: v
	self put32: v on: buf
!
imm64: v
	| u |
	u := v bitAnd: 16rFFFFFFFFFFFFFFFF.
	0 to: 7 do: [:i | buf nextPut: ((u bitShift: i * -8) bitAnd: 255)]
!
reloc: kind sym: symName addend: addend
	"A 32-bit field at the current position."
	relocs add: {buf position. symName. kind. addend}
!
isS8: v
	^v >= -128 and: [v <= 127]
!
reg: aVReg
	"Hardware number of a physical GPR (0-15) or XMM register (32-47 -> 0-15)."
	| p |
	p := aVReg physReg.
	^p >= 32 ifTrue: [p - 32] ifFalse: [p]
! !

!LTCAmd64Encoder methodsFor: 'encoding forms'!
prefix: p rexW: w r: r x: x b: b force: forceRex
	| rex |
	p notNil ifTrue: [self byte: p].
	rex := 0.
	w ifTrue: [rex := rex bitOr: 8].
	r > 7 ifTrue: [rex := rex bitOr: 4].
	x > 7 ifTrue: [rex := rex bitOr: 2].
	b > 7 ifTrue: [rex := rex bitOr: 1].
	(rex ~= 0 or: [forceRex]) ifTrue: [self byte: 16r40 + rex]
!
rr: opcodes reg: r rm: m w: w prefix: p byteR: bR byteM: bM
	"Register-direct ModRM form."
	self prefix: p rexW: w r: r x: 0 b: m force: ((bR and: [r between: 4 and: 7]) or: [bM and: [m between: 4 and: 7]]).
	opcodes do: [:o | self byte: o].
	self byte: 16rC0 + ((r bitAnd: 7) bitShift: 3) + (m bitAnd: 7)
!
rr: opcodes reg: r rm: m w: w
	self rr: opcodes reg: r rm: m w: w prefix: nil byteR: false byteM: false
!
memSpec: mem of: inst
	"{base. index. scale. disp. sym} with physical register numbers (nil when absent)."
	| base index disp |
	base := nil.
	index := nil.
	disp := mem disp.
	mem alloca notNil
		ifTrue: [
			base := 4.
			disp := disp + mem alloca stackOffset]
		ifFalse: [
			mem rspBased
				ifTrue: [base := 4]
				ifFalse: [mem baseIdx > 0 ifTrue: [base := self reg: (inst uses at: mem baseIdx)]]].
	mem indexIdx > 0 ifTrue: [index := self reg: (inst uses at: mem indexIdx)].
	^{base. index. mem scale. disp. mem sym}
!
rm: opcodes reg: r mem: spec w: w prefix: p byteR: bR trailing: nImm
	"Memory ModRM form; nImm immediate bytes follow the displacement (for RIP-relative addends)."
	| base index scale disp sym ss |
	base := spec at: 1.
	index := spec at: 2.
	scale := spec at: 3.
	disp := spec at: 4.
	sym := spec at: 5.
	self prefix: p rexW: w r: r x: (index ifNil: [0]) b: (base ifNil: [0]) force: (bR and: [r between: 4 and: 7]).
	opcodes do: [:o | self byte: o].
	ss := scale = 1 ifTrue: [0] ifFalse: [scale = 2 ifTrue: [1] ifFalse: [scale = 4 ifTrue: [2] ifFalse: [3]]].
	(base isNil and: [index isNil]) ifTrue: [
		"RIP-relative"
		self byte: ((r bitAnd: 7) bitShift: 3) + 5.
		sym notNil
			ifTrue: [
				self reloc: #pc32 sym: sym addend: disp - 4 - nImm.
				self imm32: 0]
			ifFalse: [self error: 'absolute address without symbol'].
		^self].
	base isNil ifTrue: [
		"[index*scale + disp32]"
		self byte: ((r bitAnd: 7) bitShift: 3) + 4.
		self byte: (ss bitShift: 6) + ((index bitAnd: 7) bitShift: 3) + 5.
		sym notNil ifTrue: [self reloc: #abs32s sym: sym addend: disp. self imm32: 0] ifFalse: [self imm32: disp].
		^self].
	(sym isNil and: [disp = 0 and: [(base bitAnd: 7) ~= 5]])
		ifTrue: [self modrm: 0 reg: r base: base index: index ss: ss]
		ifFalse: [
			(sym isNil and: [self isS8: disp])
				ifTrue: [
					self modrm: 1 reg: r base: base index: index ss: ss.
					self imm8: disp]
				ifFalse: [
					self modrm: 2 reg: r base: base index: index ss: ss.
					sym notNil
						ifTrue: [self reloc: #abs32s sym: sym addend: disp. self imm32: 0]
						ifFalse: [self imm32: disp]]]
!
modrm: mod reg: r base: base index: index ss: ss
	(index isNil and: [(base bitAnd: 7) ~= 4])
		ifTrue: [self byte: (mod bitShift: 6) + ((r bitAnd: 7) bitShift: 3) + (base bitAnd: 7)]
		ifFalse: [
			self byte: (mod bitShift: 6) + ((r bitAnd: 7) bitShift: 3) + 4.
			self byte: (ss bitShift: 6) + (((index ifNil: [4]) bitAnd: 7) bitShift: 3) + (base bitAnd: 7)]
!
movRR: d from: s w: is64
	"MOV d, s (GPR)."
	(d = s and: [is64]) ifTrue: [^self].
	self rr: #(16r89) reg: s rm: d w: is64
!
movaps: d from: s
	d = s ifTrue: [^self].
	self rr: #(16r0F 16r28) reg: d rm: s w: false
!
aluDigit: op
	op == #add ifTrue: [^0].
	op == #or ifTrue: [^1].
	op == #adc ifTrue: [^2].
	op == #and ifTrue: [^4].
	op == #sub ifTrue: [^5].
	op == #xor ifTrue: [^6].
	op == #cmp ifTrue: [^7].
	self error: 'not an ALU op: ' , op
!
aluRR: op d: d s: s width: w
	"op d, s at width w (#b #h #w #x)."
	| base |
	base := (self aluDigit: op) * 8.
	w == #b ifTrue: [^self rr: {base} reg: s rm: d w: false prefix: nil byteR: true byteM: true].
	self rr: {base + 1} reg: s rm: d w: w == #x prefix: (w == #h ifTrue: [16r66] ifFalse: [nil]) byteR: false byteM: false
!
aluRI: op d: d imm: imm width: w
	"op d, imm at width w."
	| digit |
	digit := self aluDigit: op.
	w == #b ifTrue: [
		self rr: #(16r80) reg: digit rm: d w: false prefix: nil byteR: false byteM: true.
		^self imm8: imm].
	(self isS8: imm)
		ifTrue: [
			self rr: #(16r83) reg: digit rm: d w: w == #x prefix: (w == #h ifTrue: [16r66] ifFalse: [nil]) byteR: false byteM: false.
			self imm8: imm]
		ifFalse: [
			(d = 0 and: [w ~~ #h])
				ifTrue: [
					self prefix: nil rexW: w == #x r: 0 x: 0 b: 0 force: false.
					self byte: digit * 8 + 5]
				ifFalse: [self rr: #(16r81) reg: digit rm: d w: w == #x prefix: (w == #h ifTrue: [16r66] ifFalse: [nil]) byteR: false byteM: false].
			w == #h ifTrue: [self imm16: imm] ifFalse: [self imm32: imm]]
!
lea: d spec: spec w: is64
	self rm: #(16r8D) reg: d mem: spec w: is64 prefix: nil byteR: false trailing: 0
!
sseRR: prefix op: opByte d: d s: s
	self rr: {16r0F. opByte} reg: d rm: s w: false prefix: prefix byteR: false byteM: false
!
ssePrefix: fSym
	^fSym == #d ifTrue: [16rF2] ifFalse: [16rF3]
! !

!LTCAmd64Encoder methodsFor: 'encoding instructions'!
encodeInst: inst
	| op |
	op := inst op.
	op == #mov ifTrue: [^self movRR: (self reg: inst defs first) from: (self reg: inst uses first) w: inst aux == #x].
	op == #fmov ifTrue: [^self movaps: (self reg: inst defs first) from: (self reg: inst uses first)].
	op == #movImm ifTrue: [^self encodeMovImm: inst].
	op == #leaSym ifTrue: [^self encodeLeaSym: inst].
	op == #lea ifTrue: [^self encodeLea: inst].
	(op == #load or: [op == #loadX]) ifTrue: [^self encodeLoad: inst].
	(op == #store or: [op == #storeX]) ifTrue: [^self encodeStore: inst].
	op == #storeImm ifTrue: [^self encodeStoreImm: inst].
	(#(#add #sub #and #or #xor #imul #adds #subs) includes: op) ifTrue: [^self encodeBinary: inst].
	(#(#addImm #andImm #orImm #xorImm #addsImm #subsImm #adcImm) includes: op) ifTrue: [^self encodeBinaryImm: inst].
	op == #imulImm ifTrue: [^self encodeImulImm: inst].
	(op == #neg or: [op == #not]) ifTrue: [^self encodeUnary: inst].
	(#(#shlImm #shrImm #sarImm #rorImm #shlCL #shrCL #sarCL) includes: op) ifTrue: [^self encodeShift: inst].
	op == #rol16 ifTrue: [
		self rr: #(16rC1) reg: 0 rm: (self reg: inst defs first) w: false prefix: 16r66 byteR: false byteM: false.
		^self imm8: inst imm].
	op == #cmp ifTrue: [^self aluRR: #cmp d: (self reg: inst uses first) s: (self reg: (inst uses at: 2)) width: inst aux].
	op == #cmpImm ifTrue: [^self encodeCmpImm: inst].
	op == #test ifTrue: [^self encodeTest: inst].
	op == #testImm ifTrue: [^self encodeTestImm: inst].
	op == #bt ifTrue: [
		self rr: #(16r0F 16rBA) reg: 4 rm: (self reg: inst uses first) w: true.
		^self imm8: inst imm].
	op == #setcc ifTrue: [^self encodeSetcc: inst].
	op == #cmov ifTrue: [^self encodeCmov: inst].
	(#(#zext8 #zext16 #sext8 #sext16 #sext32) includes: op) ifTrue: [^self encodeExtend: inst].
	op == #cqo ifTrue: [
		self prefix: nil rexW: inst aux == #x r: 0 x: 0 b: 0 force: false.
		^self byte: 16r99].
	op == #zeroRdx ifTrue: [^self rr: #(16r31) reg: 2 rm: 2 w: false].
	(op == #idiv or: [op == #div]) ifTrue: [
		^self rr: #(16rF7) reg: (op == #idiv ifTrue: [7] ifFalse: [6]) rm: (self reg: (inst uses at: 3)) w: inst aux == #x].
	op == #mulq ifTrue: [^self rr: #(16rF7) reg: 4 rm: (self reg: (inst uses at: 2)) w: true].
	op == #tzcnt ifTrue: [
		^self rr: #(16r0F 16rBC) reg: (self reg: inst defs first) rm: (self reg: inst uses first) w: inst aux == #x prefix: 16rF3 byteR: false byteM: false].
	op == #rdtsc ifTrue: [^self byte: 16r0F; byte: 16r31].
	op == #mfence ifTrue: [^self byte: 16r0F; byte: 16rAE; byte: 16rF0].
	op == #xchg ifTrue: [^self encodeXchg: inst].
	op == #fzero ifTrue: [^self rr: #(16r0F 16r57) reg: (self reg: inst defs first) rm: (self reg: inst defs first) w: false].
	(#(#fadd #fsub #fmul #fdiv) includes: op) ifTrue: [^self encodeFloatBinary: inst].
	(op == #vcmpeq8 or: [op == #vand]) ifTrue: [
		| d a b |
		d := self reg: inst defs first.
		a := self reg: inst uses first.
		b := self reg: (inst uses at: 2).
		d = b ifTrue: [b := a] ifFalse: [self movaps: d from: a].
		^self rr: {16r0F. op == #vand ifTrue: [16rDB] ifFalse: [16r74]} reg: d rm: b w: false prefix: 16r66 byteR: false byteM: false].
	op == #vmovemask8 ifTrue: [
		^self rr: #(16r0F 16rD7) reg: (self reg: inst defs first) rm: (self reg: inst uses first) w: false prefix: 16r66 byteR: false byteM: false].
	op == #pshufd0 ifTrue: [
		self rr: #(16r0F 16r70) reg: (self reg: inst defs first) rm: (self reg: inst uses first) w: false prefix: 16r66 byteR: false byteM: false.
		^self imm8: 0].
	op == #fsqrt ifTrue: [^self sseRR: (self ssePrefix: inst aux) op: 16r51 d: (self reg: inst defs first) s: (self reg: inst uses first)].
	(op == #fandM or: [op == #fxorM]) ifTrue: [
		| d |
		d := self reg: inst defs first.
		self movaps: d from: (self reg: inst uses first).
		^self rm: {16r0F. op == #fandM ifTrue: [16r54] ifFalse: [16r57]} reg: d mem: (self memSpec: inst aux of: inst) w: false prefix: nil byteR: false trailing: 0].
	op == #movqToX ifTrue: [
		^self rr: #(16r0F 16r6E) reg: (self reg: inst defs first) rm: (self reg: inst uses first) w: inst aux == #d prefix: 16r66 byteR: false byteM: false].
	op == #movqFromX ifTrue: [
		^self rr: #(16r0F 16r7E) reg: (self reg: inst uses first) rm: (self reg: inst defs first) w: inst aux == #d prefix: 16r66 byteR: false byteM: false].
	op == #cvtsi2f ifTrue: [
		| d |
		d := self reg: inst defs first.
		self rr: #(16r0F 16r57) reg: d rm: d w: false.
		^self rr: #(16r0F 16r2A) reg: d rm: (self reg: inst uses first) w: (inst aux at: 2) == #x prefix: (self ssePrefix: (inst aux at: 1)) byteR: false byteM: false].
	op == #cvttf2si ifTrue: [
		^self rr: #(16r0F 16r2C) reg: (self reg: inst defs first) rm: (self reg: inst uses first) w: (inst aux at: 1) == #x prefix: (self ssePrefix: (inst aux at: 2)) byteR: false byteM: false].
	op == #cvtf2f ifTrue: [
		^self sseRR: (inst aux == #s2d ifTrue: [16rF3] ifFalse: [16rF2]) op: 16r5A d: (self reg: inst defs first) s: (self reg: inst uses first)].
	op == #cvtu64f ifTrue: [^self encodeCvtU64ToFloat: inst].
	op == #cvttf2u64 ifTrue: [^self encodeCvtFloatToU64: inst].
	op == #ucomis ifTrue: [
		^self rr: #(16r0F 16r2E) reg: (self reg: inst uses first) rm: (self reg: (inst uses at: 2)) w: false prefix: (inst aux == #d ifTrue: [16r66] ifFalse: [nil]) byteR: false byteM: false].
	op == #call ifTrue: [
		self byte: 16rE8.
		self reloc: #plt32 sym: inst aux addend: -4.
		^self imm32: 0].
	op == #callInd ifTrue: [^self rr: #(16rFF) reg: 2 rm: (self reg: inst uses last) w: false].
	op == #br ifTrue: [^self encodeTableJump: inst].
	op == #ret ifTrue: [^self byte: 16rC3].
	op == #brk ifTrue: [^self byte: 16r0F; byte: 16r0B].
	op == #push ifTrue: [
		| r |
		r := self reg: inst uses first.
		r > 7 ifTrue: [self byte: 16r41].
		^self byte: 16r50 + (r bitAnd: 7)].
	op == #pop ifTrue: [
		| r |
		r := self reg: inst defs first.
		r > 7 ifTrue: [self byte: 16r41].
		^self byte: 16r58 + (r bitAnd: 7)].
	op == #adjSP ifTrue: [
		^inst imm < 0
			ifTrue: [self aluRI: #sub d: 4 imm: inst imm negated width: #x]
			ifFalse: [self aluRI: #add d: 4 imm: inst imm width: #x]].
	op == #fillWords ifTrue: [^self encodeFillWords].
	(#(#rmw #rmwImm #aluM #cmpMI #cmpMR #cmpRM #testMI) includes: op) ifTrue: [^self encodeMemAlu: inst].
	op == #faluM ifTrue: [
		| d |
		d := self reg: inst defs first.
		self movaps: d from: (self reg: inst uses first).
		^self rm: {16r0F. inst imm == #fadd ifTrue: [16r58] ifFalse: [inst imm == #fmul ifTrue: [16r59] ifFalse: [inst imm == #fsub ifTrue: [16r5C] ifFalse: [16r5E]]]}
			reg: d mem: (self memSpec: inst aux of: inst) w: false prefix: (self ssePrefix: (inst aux type == #f64 ifTrue: [#d] ifFalse: [#s])) byteR: false trailing: 0].
	op == #keep ifTrue: [^self].
	self error: 'unhandled x86 Machine IR op: ' , op
!
encodeMovImm: inst
	| d is64 v |
	d := self reg: inst defs first.
	is64 := inst aux == #x.
	v := inst imm bitAnd: (is64 ifTrue: [16rFFFFFFFFFFFFFFFF] ifFalse: [16rFFFFFFFF]).
	(v = 0 and: [(self flagsLiveAfter: inst) not]) ifTrue: [
		^self rr: #(16r31) reg: d rm: d w: false].
	v <= 16rFFFFFFFF ifTrue: [
		d > 7 ifTrue: [self byte: 16r41].
		self byte: 16rB8 + (d bitAnd: 7).
		^self imm32: v].
	v >= 16rFFFFFFFF80000000 ifTrue: [
		self rr: #(16rC7) reg: 0 rm: d w: true.
		^self imm32: v].
	self byte: (d > 7 ifTrue: [16r49] ifFalse: [16r48]).
	self byte: 16rB8 + (d bitAnd: 7).
	self imm64: v
!
encodeLeaSym: inst
	| d |
	d := self reg: inst defs first.
	inst imm == true
		ifTrue: [
			"mov d, [rip + sym@GOTPCREL]"
			self prefix: nil rexW: true r: d x: 0 b: 0 force: false.
			self byte: 16r8B; byte: ((d bitAnd: 7) bitShift: 3) + 5.
			self reloc: #gotpcrelx sym: inst aux addend: -4.
			self imm32: 0]
		ifFalse: [
			"mov d32, imm32 (non-PIE: every local symbol is below 4 GB); aux is a symbol or {symbol. addend}"
			d > 7 ifTrue: [self byte: 16r41].
			self byte: 16rB8 + (d bitAnd: 7).
			inst aux isArray
				ifTrue: [self reloc: #abs32 sym: inst aux first addend: inst aux last]
				ifFalse: [self reloc: #abs32 sym: inst aux addend: 0].
			self imm32: 0]
!
encodeLea: inst
	| d spec is64 |
	d := self reg: inst defs first.
	spec := self memSpec: inst aux of: inst.
	is64 := inst aux type ~~ #i32.
	"lea d, [b] -> mov"
	((spec at: 2) isNil and: [(spec at: 4) = 0 and: [(spec at: 5) isNil and: [(spec at: 1) notNil]]]) ifTrue: [
		^self movRR: d from: (spec at: 1) w: is64].
	self lea: d spec: spec w: is64
!
encodeLoad: inst
	| d t spec |
	d := self reg: inst defs first.
	spec := self memSpec: inst aux of: inst.
	inst op == #loadX ifTrue: [^self rm: #(16r0F 16r10) reg: d mem: spec w: false prefix: nil byteR: false trailing: 0].
	t := inst aux type.
	(t == #u8 or: [t == #bool]) ifTrue: [^self rm: #(16r0F 16rB6) reg: d mem: spec w: false prefix: nil byteR: false trailing: 0].
	t == #i8 ifTrue: [^self rm: #(16r0F 16rBE) reg: d mem: spec w: true prefix: nil byteR: false trailing: 0].
	t == #u16 ifTrue: [^self rm: #(16r0F 16rB7) reg: d mem: spec w: false prefix: nil byteR: false trailing: 0].
	t == #i16 ifTrue: [^self rm: #(16r0F 16rBF) reg: d mem: spec w: true prefix: nil byteR: false trailing: 0].
	(t == #u32 or: [t == #i32]) ifTrue: [^self rm: #(16r8B) reg: d mem: spec w: false prefix: nil byteR: false trailing: 0].
	t == #f64 ifTrue: [^self rm: #(16r0F 16r10) reg: d mem: spec w: false prefix: 16rF2 byteR: false trailing: 0].
	t == #f32 ifTrue: [^self rm: #(16r0F 16r10) reg: d mem: spec w: false prefix: 16rF3 byteR: false trailing: 0].
	self rm: #(16r8B) reg: d mem: spec w: true prefix: nil byteR: false trailing: 0
!
encodeStore: inst
	| v t spec sz |
	v := self reg: inst uses first.
	spec := self memSpec: inst aux of: inst.
	inst op == #storeX ifTrue: [^self rm: #(16r0F 16r11) reg: v mem: spec w: false prefix: nil byteR: false trailing: 0].
	t := inst aux type.
	t == #f64 ifTrue: [^self rm: #(16r0F 16r11) reg: v mem: spec w: false prefix: 16rF2 byteR: false trailing: 0].
	t == #f32 ifTrue: [^self rm: #(16r0F 16r11) reg: v mem: spec w: false prefix: 16rF3 byteR: false trailing: 0].
	sz := LTCType byteSize: t.
	sz = 1 ifTrue: [^self rm: #(16r88) reg: v mem: spec w: false prefix: nil byteR: true trailing: 0].
	sz = 2 ifTrue: [^self rm: #(16r89) reg: v mem: spec w: false prefix: 16r66 byteR: false trailing: 0].
	self rm: #(16r89) reg: v mem: spec w: sz = 8 prefix: nil byteR: false trailing: 0
!
encodeStoreImm: inst
	| spec sz |
	spec := self memSpec: inst aux of: inst.
	sz := LTCType byteSize: inst aux type.
	sz = 1 ifTrue: [
		self rm: #(16rC6) reg: 0 mem: spec w: false prefix: nil byteR: false trailing: 1.
		^self imm8: inst imm].
	sz = 2 ifTrue: [
		self rm: #(16rC7) reg: 0 mem: spec w: false prefix: 16r66 byteR: false trailing: 2.
		^self imm16: inst imm].
	self rm: #(16rC7) reg: 0 mem: spec w: sz = 8 prefix: nil byteR: false trailing: 4.
	self imm32: inst imm
!
encodeBinary: inst
	| op d a b w is64 base |
	op := inst op.
	d := self reg: inst defs first.
	a := self reg: inst uses first.
	b := self reg: (inst uses at: 2).
	w := inst aux.
	is64 := w == #x.
	base := op == #adds ifTrue: [#add] ifFalse: [op == #subs ifTrue: [#sub] ifFalse: [op]].
	(d ~= a and: [d = b]) ifTrue: [
		(#(#add #and #or #xor #imul #adds) includes: op) ifTrue: [
			"commutative: d = b op a"
			b := a.
			a := d]
		ifFalse: [
			op == #sub ifTrue: [
				"d = -b + a"
				self rr: #(16rF7) reg: 3 rm: d w: is64.
				^self aluRR: #add d: d s: a width: w].
			"subs: through r11"
			self movRR: 11 from: a w: true.
			self aluRR: #sub d: 11 s: b width: w.
			^self movRR: d from: 11 w: true]].
	(op == #add and: [d ~= a]) ifTrue: [
		^self lea: d spec: {a. b. 1. 0. nil} w: is64].
	self movRR: d from: a w: true.
	base == #imul ifTrue: [^self rr: #(16r0F 16rAF) reg: d rm: b w: is64].
	self aluRR: base d: d s: b width: w
!
encodeBinaryImm: inst
	| op d a imm w base |
	op := inst op.
	d := self reg: inst defs first.
	a := self reg: inst uses first.
	imm := inst imm.
	w := inst aux.
	(op == #addImm and: [d ~= a]) ifTrue: [
		^self lea: d spec: {a. nil. 1. imm. nil} w: w == #x].
	(op == #addImm and: [imm = 0]) ifTrue: [^self movRR: d from: a w: w == #x].
	base := op == #addImm ifTrue: [#add] ifFalse: [
		op == #addsImm ifTrue: [#add] ifFalse: [
			op == #subsImm ifTrue: [#sub] ifFalse: [
				op == #andImm ifTrue: [#and] ifFalse: [
					op == #orImm ifTrue: [#or] ifFalse: [
						op == #xorImm ifTrue: [#xor] ifFalse: [#adc]]]]]].
	self movRR: d from: a w: true.
	self aluRI: base d: d imm: imm width: w
!
encodeImulImm: inst
	| d a imm is64 |
	d := self reg: inst defs first.
	a := self reg: inst uses first.
	imm := inst imm.
	is64 := inst aux == #x.
	(self isS8: imm)
		ifTrue: [
			self rr: #(16r6B) reg: d rm: a w: is64.
			self imm8: imm]
		ifFalse: [
			self rr: #(16r69) reg: d rm: a w: is64.
			self imm32: imm]
!
encodeUnary: inst
	| d |
	d := self reg: inst defs first.
	self movRR: d from: (self reg: inst uses first) w: true.
	self rr: #(16rF7) reg: (inst op == #neg ifTrue: [3] ifFalse: [2]) rm: d w: inst aux == #x
!
encodeShift: inst
	| op d digit is64 |
	op := inst op.
	d := self reg: inst defs first.
	is64 := inst aux == #x.
	digit := (op == #shlImm or: [op == #shlCL]) ifTrue: [4] ifFalse: [
		(op == #shrImm or: [op == #shrCL]) ifTrue: [5] ifFalse: [
			(op == #sarImm or: [op == #sarCL]) ifTrue: [7] ifFalse: [1]]].
	self movRR: d from: (self reg: inst uses first) w: true.
	(op == #shlCL or: [op == #shrCL or: [op == #sarCL]]) ifTrue: [
		^self rr: #(16rD3) reg: digit rm: d w: is64].
	inst imm = 1
		ifTrue: [self rr: #(16rD1) reg: digit rm: d w: is64]
		ifFalse: [
			self rr: #(16rC1) reg: digit rm: d w: is64.
			self imm8: inst imm]
!
encodeCmpImm: inst
	| a w imm |
	a := self reg: inst uses first.
	w := inst aux.
	imm := inst imm.
	"TEST sets the flags CMP with 0 would."
	imm = 0 ifTrue: [^self encodeTestRR: a with: a width: w].
	self aluRI: #cmp d: a imm: imm width: w
!
encodeTest: inst
	^self encodeTestRR: (self reg: inst uses first) with: (self reg: (inst uses at: 2)) width: inst aux
!
encodeTestRR: a with: b width: w
	w == #b ifTrue: [^self rr: #(16r84) reg: b rm: a w: false prefix: nil byteR: true byteM: true].
	self rr: #(16r85) reg: b rm: a w: w == #x prefix: (w == #h ifTrue: [16r66] ifFalse: [nil]) byteR: false byteM: false
!
encodeTestImm: inst
	| a w imm |
	a := self reg: inst uses first.
	w := inst aux.
	imm := inst imm.
	(w == #b or: [imm >= 0 and: [imm <= 255]]) ifTrue: [
		a = 0
			ifTrue: [self byte: 16rA8]
			ifFalse: [self rr: #(16rF6) reg: 0 rm: a w: false prefix: nil byteR: false byteM: true].
		^self imm8: imm].
	w == #h ifTrue: [
		self rr: #(16rF7) reg: 0 rm: a w: false prefix: 16r66 byteR: false byteM: false.
		^self imm16: imm].
	a = 0
		ifTrue: [
			self prefix: nil rexW: w == #x r: 0 x: 0 b: 0 force: false.
			self byte: 16rA9]
		ifFalse: [self rr: #(16rF7) reg: 0 rm: a w: w == #x].
	self imm32: imm
!
setcc: ccNum reg: d
	self rr: {16r0F. 16r90 + ccNum} reg: 0 rm: d w: false prefix: nil byteR: false byteM: true
!
encodeSetcc: inst
	| d cc |
	d := self reg: inst defs first.
	cc := inst imm.
	(cc == #feq or: [cc == #fne])
		ifTrue: [
			self setcc: (cc == #feq ifTrue: [4] ifFalse: [5]) reg: d.
			self setcc: (cc == #feq ifTrue: [11] ifFalse: [10]) reg: 11.
			self rr: {cc == #feq ifTrue: [16r20] ifFalse: [16r08]} reg: 11 rm: d w: false prefix: nil byteR: true byteM: true]
		ifFalse: [self setcc: (self condCode: cc) reg: d].
	self rr: #(16r0F 16rB6) reg: d rm: d w: false prefix: nil byteR: false byteM: true
!
encodeCmov: inst
	| d t a cc is64 |
	d := self reg: inst defs first.
	t := self reg: inst uses first.
	a := self reg: (inst uses at: 2).
	cc := inst imm.
	is64 := inst aux == #x.
	(d = a and: [d ~= t]) ifTrue: [
		"d = cc ? d : t, i.e. d = (inverted cc) ? t : d"
		^self rr: {16r0F. 16r40 + (self condCode: (self invertCond: cc))} reg: d rm: t w: is64].
	self movRR: d from: t w: true.
	self rr: {16r0F. 16r40 + (self condCode: cc)} reg: d rm: a w: is64
!
encodeExtend: inst
	| op d s |
	op := inst op.
	d := self reg: inst defs first.
	s := self reg: inst uses first.
	op == #zext8 ifTrue: [^self rr: #(16r0F 16rB6) reg: d rm: s w: false prefix: nil byteR: false byteM: true].
	op == #zext16 ifTrue: [^self rr: #(16r0F 16rB7) reg: d rm: s w: false].
	op == #sext8 ifTrue: [^self rr: #(16r0F 16rBE) reg: d rm: s w: inst aux == #x prefix: nil byteR: false byteM: true].
	op == #sext16 ifTrue: [^self rr: #(16r0F 16rBF) reg: d rm: s w: inst aux == #x].
	self rr: #(16r63) reg: d rm: s w: true
!
encodeXchg: inst
	| d spec sz |
	d := self reg: inst defs first.
	spec := self memSpec: inst aux of: inst.
	self movRR: d from: (self reg: inst uses first) w: true.
	sz := LTCType byteSize: inst aux type.
	sz = 1 ifTrue: [^self rm: #(16r86) reg: d mem: spec w: false prefix: nil byteR: true trailing: 0].
	sz = 2 ifTrue: [^self rm: #(16r87) reg: d mem: spec w: false prefix: 16r66 byteR: false trailing: 0].
	self rm: #(16r87) reg: d mem: spec w: sz = 8 prefix: nil byteR: false trailing: 0
!
encodeFloatBinary: inst
	| op d a b p opByte |
	op := inst op.
	d := self reg: inst defs first.
	a := self reg: inst uses first.
	b := self reg: (inst uses at: 2).
	p := self ssePrefix: inst aux.
	opByte := op == #fadd ifTrue: [16r58] ifFalse: [op == #fmul ifTrue: [16r59] ifFalse: [op == #fsub ifTrue: [16r5C] ifFalse: [16r5E]]].
	(d ~= a and: [d = b]) ifTrue: [
		(op == #fadd or: [op == #fmul])
			ifTrue: [^self sseRR: p op: opByte d: d s: a].
		self movaps: 15 from: b.
		self movaps: d from: a.
		^self sseRR: p op: opByte d: d s: 15].
	self movaps: d from: a.
	self sseRR: p op: opByte d: d s: b
!
encodeCvtU64ToFloat: inst
	"test s,s; js big; cvtsi2 d,s; jmp done; big: r11 = s>>1 | s&1; cvtsi2 d,r11; add d,d; done:"
	| d s p tail saved |
	d := self reg: inst defs first.
	s := self reg: inst uses first.
	p := self ssePrefix: inst aux.
	self rr: #(16r85) reg: s rm: s w: true.
	saved := buf.
	tail := WriteStream on: (ByteArray new: 32).
	buf := tail.
	self rr: #(16r0F 16r57) reg: d rm: d w: false.
	self rr: #(16r0F 16r2A) reg: d rm: s w: true prefix: p byteR: false byteM: false.
	buf := saved.
	self byte: 16r78; byte: tail contents size + 2.
	buf nextPutAll: tail contents.
	tail := WriteStream on: (ByteArray new: 32).
	buf := tail.
	self movRR: 11 from: s w: true.
	self rr: #(16rD1) reg: 5 rm: 11 w: true.
	self byte: 16r73; byte: 4.
	self rr: #(16r83) reg: 1 rm: 11 w: true.
	self imm8: 1.
	self rr: #(16r0F 16r57) reg: d rm: d w: false.
	self rr: #(16r0F 16r2A) reg: d rm: 11 w: true prefix: p byteR: false byteM: false.
	self sseRR: p op: 16r58 d: d s: d.
	buf := saved.
	self byte: 16rEB; byte: tail contents size.
	buf nextPutAll: tail contents
!
encodeCvtFloatToU64: inst
	"ucomis s,[2^63]; jae big; cvtt d,s; jmp done; big: xmm15 = s - 2^63; cvtt d,xmm15; btc d,63; done:"
	| d s p sym tail saved bigPart |
	d := self reg: inst defs first.
	s := self reg: inst uses first.
	p := self ssePrefix: inst aux.
	sym := inst imm.
	self rm: #(16r0F 16r2E) reg: s mem: {nil. nil. 1. 0. sym} w: false prefix: (inst aux == #d ifTrue: [16r66] ifFalse: [nil]) byteR: false trailing: 0.
	saved := buf.
	"The fast path and the big path are assembled first to know the jump distances; relocations are rebased."
	tail := WriteStream on: (ByteArray new: 32).
	buf := tail.
	self rr: #(16r0F 16r2C) reg: d rm: s w: true prefix: p byteR: false byteM: false.
	buf := saved.
	bigPart := self bytesOf: [
		self movaps: 15 from: s.
		self rm: #(16r0F 16r5C) reg: 15 mem: {nil. nil. 1. 0. sym} w: false prefix: p byteR: false trailing: 0.
		self rr: #(16r0F 16r2C) reg: d rm: 15 w: true prefix: p byteR: false byteM: false.
		self rr: #(16r0F 16rBA) reg: 7 rm: d w: true.
		self imm8: 63].
	self byte: 16r73; byte: tail contents size + 2.
	buf nextPutAll: tail contents.
	self byte: 16rEB; byte: (bigPart at: 1) size.
	(bigPart at: 2) do: [:r | relocs add: {buf position + (r at: 1). r at: 2. r at: 3. r at: 4}].
	buf nextPutAll: (bigPart at: 1)
!
bytesOf: aBlock
	"Answer {bytes. relocs} assembled by aBlock in a fresh buffer (reloc offsets relative to it)."
	| savedBuf savedRelocs result |
	savedBuf := buf.
	savedRelocs := relocs.
	buf := WriteStream on: (ByteArray new: 32).
	relocs := OrderedCollection new.
	aBlock value.
	result := {buf contents. relocs asArray}.
	buf := savedBuf.
	relocs := savedRelocs.
	^result
!
encodeMemAlu: inst
	"Integer ALU operations with a memory operand: read-modify-write, load-op, compare and test."
	| op spec sz w p imm immBytes |
	op := inst op.
	spec := self memSpec: inst aux of: inst.
	sz := LTCType byteSize: inst aux type.
	w := sz = 8.
	p := sz = 2 ifTrue: [16r66] ifFalse: [nil].
	(op == #rmwImm or: [op == #cmpMI or: [op == #testMI]]) ifTrue: [
		| digit |
		imm := op == #rmwImm ifTrue: [inst imm at: 2] ifFalse: [inst imm].
		op == #testMI
			ifTrue: [
				immBytes := sz = 1 ifTrue: [1] ifFalse: [sz = 2 ifTrue: [2] ifFalse: [4]].
				self rm: {sz = 1 ifTrue: [16rF6] ifFalse: [16rF7]} reg: 0 mem: spec w: w prefix: p byteR: false trailing: immBytes]
			ifFalse: [
				digit := op == #cmpMI ifTrue: [7] ifFalse: [self aluDigit: (inst imm at: 1)].
				immBytes := (sz = 1 or: [self isS8: imm]) ifTrue: [1] ifFalse: [sz = 2 ifTrue: [2] ifFalse: [4]].
				self rm: {sz = 1 ifTrue: [16r80] ifFalse: [immBytes = 1 ifTrue: [16r83] ifFalse: [16r81]]} reg: digit mem: spec w: w prefix: p byteR: false trailing: immBytes].
		immBytes = 1 ifTrue: [^self imm8: imm].
		immBytes = 2 ifTrue: [^self imm16: imm].
		^self imm32: imm].
	op == #rmw ifTrue: [
		^self rm: {(self aluDigit: inst imm) * 8 + (sz = 1 ifTrue: [0] ifFalse: [1])} reg: (self reg: inst uses first) mem: spec w: w prefix: p byteR: sz = 1 trailing: 0].
	op == #cmpMR ifTrue: [
		^self rm: {sz = 1 ifTrue: [16r38] ifFalse: [16r39]} reg: (self reg: inst uses first) mem: spec w: w prefix: p byteR: sz = 1 trailing: 0].
	op == #cmpRM ifTrue: [
		^self rm: {sz = 1 ifTrue: [16r3A] ifFalse: [16r3B]} reg: (self reg: inst uses first) mem: spec w: w prefix: p byteR: sz = 1 trailing: 0].
	"aluM: d = x op [m]"
	self movRR: (self reg: inst defs first) from: (self reg: inst uses first) w: true.
	inst imm == #imul ifTrue: [
		^self rm: #(16r0F 16rAF) reg: (self reg: inst defs first) mem: spec w: w prefix: nil byteR: false trailing: 0].
	self rm: {(self aluDigit: inst imm) * 8 + 3} reg: (self reg: inst defs first) mem: spec w: w prefix: nil byteR: false trailing: 0
!
encodeTableJump: inst
	"jmp [table + idx*8]"
	| idx |
	idx := self reg: inst uses first.
	self prefix: nil rexW: false r: 0 x: idx b: 0 force: false.
	self byte: 16rFF; byte: 16r24; byte: 16rC5 + ((idx bitAnd: 7) bitShift: 3).
	self reloc: #abs32s sym: (self jumpTableSymbol: inst aux) addend: 0.
	self imm32: 0
!
encodeFillWords
	"rdi = start, rcx = count, rax = value: a store loop below 8 words, rep stosq above.
	 cmp rcx, 8; jae rep; test rcx, rcx; jz done; loop: mov [rdi], rax; add rdi, 8; dec rcx; jnz loop; jmp done; rep: rep stosq; done:"
	buf nextPutAll: #[16r48 16r83 16rF9 16r08 16r73 16r13 16r48 16r85 16rC9 16r74 16r11 16r48 16r89 16r07 16r48 16r83 16rC7 16r08 16r48 16rFF 16rC9 16r75 16rF4 16rEB 16r03 16rF3 16r48 16rAB]
! !
