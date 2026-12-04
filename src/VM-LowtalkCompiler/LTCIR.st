Object subclass: #LTCType
	instanceVariableNames: ''
	classVariableNames: ''
	package: 'VM-LowtalkCompiler'!

LTCType comment: 'Utility methods for Lowtalk compiler IR types, represented as Symbols: #void #bool #i8 #u8 #i16 #u16 #i32 #u32 #i64 #u64 #ptr #f32 #f64.'!

Object subclass: #LTCModule
	instanceVariableNames: 'abi functions functionMap globals globalMap strings stringMap literals literalMap externSymbols weakExternSymbols primitiveTableGlobal primitiveCountGlobal profileData globalLayout'
	classVariableNames: ''
	package: 'VM-LowtalkCompiler'!

LTCModule comment: 'I am a whole-program Lowtalk compilation unit: functions, globals, deduplicated C string literals, deduplicated constant literals (float constants, SIMD masks), and external symbol declarations.'!

Object subclass: #LTCLiteral
	instanceVariableNames: 'name bytes alignment'
	classVariableNames: ''
	package: 'VM-LowtalkCompiler'!

LTCLiteral comment: 'I am a read-only constant in the literal pool of an LTCModule, addressed by my local symbol L_.cst.<n>.'!

Object subclass: #LTCGlobal
	instanceVariableNames: 'name cType byteSize alignment isStatic isConst isZeroInit initData relocations'
	classVariableNames: ''
	package: 'VM-LowtalkCompiler'!

LTCGlobal comment: 'I am a global variable in __DATA,__bss (zero-initialized), __DATA,__data (initialized), or __TEXT,__const / __DATA,__const.'!

Object subclass: #LTCAlloca
	instanceVariableNames: 'name cType byteSize alignment stackOffset'
	classVariableNames: ''
	package: 'VM-LowtalkCompiler'!

LTCAlloca comment: 'I am a stack-allocated local variable (address-taken scalar, struct, or local array).'!

Object subclass: #LTCJumpTable
	instanceVariableNames: 'id entries targetBlocks pinnedReg'
	classVariableNames: ''
	package: 'VM-LowtalkCompiler'!

LTCJumpTable comment: 'I am a jump table (computed goto table or dense switch table) mapping integer indices to LTCBlocks.'!

Object subclass: #LTCFunction
	instanceVariableNames: 'module name returnType paramTypes paramNames isStatic isExport isNoReturn hasComputedGoto params allocas blocks jumpTables nextInstId nextBlockId nextTableId pinnedVars pinnedRegs regAllocInfo machineBlocks'
	classVariableNames: ''
	package: 'VM-LowtalkCompiler'!

LTCFunction comment: 'I am a compiled Lowtalk function in SSA CFG form.'!

Object subclass: #LTCBlock
	instanceVariableNames: 'id name function phis instructions predecessors successors idom domChildren rpoIndex loopDepth isCold execCount sealed incompletePhis varDefs'
	classVariableNames: ''
	package: 'VM-LowtalkCompiler'!

LTCBlock comment: 'I am a basic block in an LTCFunction.'!

Object subclass: #LTCInst
	instanceVariableNames: 'id op type operands aux block replacement pinPriority'
	classVariableNames: ''
	package: 'VM-LowtalkCompiler'!

LTCInst comment: 'I am an SSA IR instruction.'!

!LTCType class methodsFor: 'converting'!
fromCType: aCType
	| t |
	aCType isNil ifTrue: [^#void].
	t := aCType.
	t isConst ifTrue: [t := t base].
	t isVoid ifTrue: [^#void].
	t isBool ifTrue: [^#bool].
	t isPointerLike ifTrue: [^#ptr].
	t isFunction ifTrue: [^#ptr].
	t isFloat ifTrue: [^t size = 4 ifTrue: [#f32] ifFalse: [#f64]].
	t isInteger ifTrue: [
		t size = 1 ifTrue: [^t isSigned ifTrue: [#i8] ifFalse: [#u8]].
		t size = 2 ifTrue: [^t isSigned ifTrue: [#i16] ifFalse: [#u16]].
		t size = 4 ifTrue: [^t isSigned ifTrue: [#i32] ifFalse: [#u32]].
		^t isSigned ifTrue: [#i64] ifFalse: [#u64]].
	(t isKindOf: COpaqueType) ifTrue: [t name = '__m128i' ifTrue: [^#v128]].
	"Opaque / struct fallback (passed by address)"
	^#ptr
! !

!LTCType class methodsFor: 'testing'!
isFloat: aType
	^aType == #f32 or: [aType == #f64]
!
isSigned: aType
	^aType == #i8 or: [aType == #i16 or: [aType == #i32 or: [aType == #i64]]]
!
isUnsigned: aType
	^aType == #u8 or: [aType == #u16 or: [aType == #u32 or: [aType == #u64 or: [aType == #bool or: [aType == #ptr]]]]]
!
isInteger: aType
	^(self isFloat: aType) not and: [aType ~~ #void]
!
is64Bit: aType
	^aType == #i64 or: [aType == #u64 or: [aType == #ptr or: [aType == #f64]]]
!
is32BitOrLess: aType
	^(self is64Bit: aType) not and: [aType ~~ #void]
!
byteSize: aType
	aType == #v128 ifTrue: [^16].
	(aType == #i64 or: [aType == #u64 or: [aType == #ptr or: [aType == #f64]]]) ifTrue: [^8].
	(aType == #i32 or: [aType == #u32 or: [aType == #f32]]) ifTrue: [^4].
	(aType == #i16 or: [aType == #u16]) ifTrue: [^2].
	(aType == #i8 or: [aType == #u8 or: [aType == #bool]]) ifTrue: [^1].
	^0
!
bitWidth: aType
	^(self byteSize: aType) * 8
!
unsignedOfSize: bytes
	bytes = 1 ifTrue: [^#u8].
	bytes = 2 ifTrue: [^#u16].
	bytes = 4 ifTrue: [^#u32].
	^#u64
!
signedOfSize: bytes
	bytes = 1 ifTrue: [^#i8].
	bytes = 2 ifTrue: [^#i16].
	bytes = 4 ifTrue: [^#i32].
	^#i64
! !

!LTCModule class methodsFor: 'instance creation'!
abi: anABI
	^self new setABI: anABI
! !

!LTCModule methodsFor: 'initialization'!
setABI: anABI
	abi := anABI.
	functions := OrderedCollection new.
	functionMap := Dictionary new.
	globals := OrderedCollection new.
	globalMap := Dictionary new.
	strings := OrderedCollection new.
	stringMap := Dictionary new.
	literals := OrderedCollection new.
	literalMap := Dictionary new.
	externSymbols := Set new.
	weakExternSymbols := Set new
! !

!LTCModule methodsFor: 'accessing'!
abi
	^abi
!
profileData
	^profileData
!
profileData: anLTCProfileData
	profileData := anLTCProfileData
!
functions
	^functions
!
functionNamed: aString
	^functionMap at: aString ifAbsent: [nil]
!
addFunction: anLTCFunction
	functions add: anLTCFunction.
	functionMap at: anLTCFunction name put: anLTCFunction.
	^anLTCFunction
!
pruneFunctions: keptSet
	functions := functions select: [:f | keptSet includes: f].
	functionMap := Dictionary new: functions size * 2.
	functions do: [:f | functionMap at: f name put: f]
!
globals
	^globals
!
globalNamed: aString
	^globalMap at: aString ifAbsent: [nil]
!
addGlobal: anLTCGlobal
	globals add: anLTCGlobal.
	globalMap at: anLTCGlobal name put: anLTCGlobal.
	globalLayout := nil.
	^anLTCGlobal
!
globalLayout
	"IdentityDictionary: each global -> {isZeroInit. offset}: zero-initialized globals in one section (.bss), the others in another (.data), each at its alignment (8 to 64); scalars (up to 16 bytes) first, so that a function's globals tend to lie within a byte displacement of each other, then the rest, each group in declaration order."
	| dataOff bssOff |
	globalLayout notNil ifTrue: [^globalLayout].
	globalLayout := IdentityDictionary new: globals size * 2.
	dataOff := 0.
	bssOff := 0.
	((globals select: [:g | g byteSize <= 16]) , (globals reject: [:g | g byteSize <= 16])) do: [:g |
		| align |
		align := (g alignment max: 8) min: 64.
		g isZeroInit
			ifTrue: [
				bssOff := (bssOff + align - 1) // align * align.
				globalLayout at: g put: {true. bssOff}.
				bssOff := bssOff + g byteSize]
			ifFalse: [
				dataOff := (dataOff + align - 1) // align * align.
				globalLayout at: g put: {false. dataOff}.
				dataOff := dataOff + g byteSize]].
	^globalLayout
!
strings
	^strings
!
internString: aString
	"Return the 1-based index of aString in the deduplicated string table."
	^stringMap at: aString ifAbsentPut: [
		strings add: aString.
		strings size]
!
literals
	"The LTCLiterals in the order interned."
	^literals
!
internLiteral: aByteArray alignment: anInteger
	"Answer the local symbol of a read-only constant with these bytes and alignment, shared with any equal one."
	| key |
	key := WriteStream on: String new.
	key print: anInteger.
	aByteArray do: [:b | key nextPut: Character space; print: b].
	^literalMap at: key contents ifAbsentPut: [
		| lit |
		lit := LTCLiteral name: 'L_.cst.' , (literals size + 1) printString bytes: aByteArray copy alignment: anInteger.
		literals add: lit.
		lit name]
!
externSymbols
	^externSymbols
!
weakExternSymbols
	^weakExternSymbols
!
noteExtern: aCName
	externSymbols add: aCName
!
noteWeakExtern: aCName
	weakExternSymbols add: aCName
!
isDefinedFunction: aCName
	^functionMap includesKey: aCName
!
isDefinedGlobal: aCName
	^globalMap includesKey: aCName
! !

!LTCLiteral class methodsFor: 'instance creation'!
name: aString bytes: aByteArray alignment: anInteger
	^self new setName: aString bytes: aByteArray alignment: anInteger
! !

!LTCLiteral methodsFor: 'initialization'!
setName: aString bytes: aByteArray alignment: anInteger
	name := aString.
	bytes := aByteArray.
	alignment := anInteger
! !

!LTCLiteral methodsFor: 'accessing'!
name
	^name
!
bytes
	^bytes
!
alignment
	^alignment
! !

!LTCGlobal class methodsFor: 'instance creation'!
name: aString size: bytes alignment: align static: isStaticBool
	^self new setName: aString size: bytes alignment: align static: isStaticBool
! !

!LTCGlobal methodsFor: 'initialization'!
setName: aString size: bytes alignment: align static: isStaticBool
	name := aString.
	byteSize := bytes.
	alignment := align max: 1.
	isStatic := isStaticBool.
	isConst := false.
	isZeroInit := true.
	relocations := OrderedCollection new
! !

!LTCGlobal methodsFor: 'accessing'!
name
	^name
!
cType
	^cType
!
cType: aCType
	cType := aCType
!
byteSize
	^byteSize
!
alignment
	^alignment
!
isStatic
	^isStatic
!
isConst
	^isConst
!
isConst: aBoolean
	isConst := aBoolean
!
isZeroInit
	^isZeroInit
!
initData
	^initData
!
initData: aByteArray
	initData := aByteArray.
	isZeroInit := false
!
relocations
	"OrderedCollection of {offsetInGlobal. symbolNameOrStringIndex. kind (#symbol | #string | #func)}"
	^relocations
!
addRelocationAt: byteOffset target: targetName kind: kindSymbol
	relocations add: {byteOffset. targetName. kindSymbol}
! !

!LTCAlloca class methodsFor: 'instance creation'!
name: aString size: bytes alignment: align
	^self new setName: aString size: bytes alignment: align
! !

!LTCAlloca methodsFor: 'initialization'!
setName: aString size: bytes alignment: align
	name := aString.
	byteSize := bytes.
	alignment := align max: 1.
	stackOffset := 0
! !

!LTCAlloca methodsFor: 'accessing'!
name
	^name
!
cType
	^cType
!
cType: aCType
	cType := aCType
!
byteSize
	^byteSize
!
alignment
	^alignment
!
stackOffset
	^stackOffset
!
stackOffset: anInteger
	stackOffset := anInteger
! !

!LTCJumpTable class methodsFor: 'instance creation'!
id: anInteger targets: anArrayOfBlocks
	^self new setId: anInteger targets: anArrayOfBlocks
! !

!LTCJumpTable methodsFor: 'initialization'!
setId: anInteger targets: anArrayOfBlocks
	id := anInteger.
	targetBlocks := anArrayOfBlocks
! !

!LTCJumpTable methodsFor: 'accessing'!
id
	^id
!
targetBlocks
	^targetBlocks
!
targetBlocks: anArray
	targetBlocks := anArray
!
pinnedReg
	^pinnedReg
!
pinnedReg: aRegNumberOrNil
	pinnedReg := aRegNumberOrNil
! !

!LTCFunction class methodsFor: 'instance creation'!
module: anLTCModule name: aString returnType: retType paramTypes: pTypes
	^self new setModule: anLTCModule name: aString returnType: retType paramTypes: pTypes
! !

!LTCFunction methodsFor: 'initialization'!
setModule: anLTCModule name: aString returnType: retType paramTypes: pTypes
	module := anLTCModule.
	name := aString.
	returnType := retType.
	paramTypes := pTypes asArray.
	paramNames := #().
	isStatic := false.
	isExport := false.
	isNoReturn := false.
	hasComputedGoto := false.
	params := OrderedCollection new.
	allocas := OrderedCollection new.
	blocks := OrderedCollection new.
	jumpTables := OrderedCollection new.
	nextInstId := 0.
	nextBlockId := 0.
	nextTableId := 0.
	pinnedVars := Dictionary new.
	pinnedRegs := Set new
! !

!LTCFunction methodsFor: 'accessing'!
module
	^module
!
name
	^name
!
returnType
	^returnType
!
paramTypes
	^paramTypes
!
paramNames
	^paramNames
!
paramNames: anArray
	paramNames := anArray
!
isStatic
	^isStatic
!
isStatic: aBoolean
	isStatic := aBoolean
!
isExport
	^isExport
!
isExport: aBoolean
	isExport := aBoolean
!
isNoReturn
	^isNoReturn
!
isNoReturn: aBoolean
	isNoReturn := aBoolean
!
hasComputedGoto
	^hasComputedGoto
!
hasComputedGoto: aBoolean
	hasComputedGoto := aBoolean
!
params
	^params
!
allocas
	^allocas
!
blocks
	^blocks
!
blocks: aCollection
	blocks := aCollection
!
entryBlock
	^blocks first
!
jumpTables
	^jumpTables
!
pinnedVars
	^pinnedVars
!
pinnedRegs
	^pinnedRegs
!
machineBlocks
	^machineBlocks
!
machineBlocks: aCollection
	machineBlocks := aCollection
!
regAllocInfo
	^regAllocInfo
!
regAllocInfo: anObject
	regAllocInfo := anObject
! !

!LTCFunction methodsFor: 'building'!
newBlock: aName
	| b |
	nextBlockId := nextBlockId + 1.
	b := LTCBlock id: nextBlockId name: aName function: self.
	blocks add: b.
	^b
!
newInst: opSymbol type: typeSymbol operands: opArray aux: auxVal
	nextInstId := nextInstId + 1.
	^LTCInst id: nextInstId op: opSymbol type: typeSymbol operands: opArray aux: auxVal
!
newAlloca: aName size: bytes alignment: align
	| a |
	a := LTCAlloca name: aName size: bytes alignment: align.
	allocas add: a.
	^a
!
newJumpTable: targetArray
	| jt |
	nextTableId := nextTableId + 1.
	jt := LTCJumpTable id: nextTableId targets: targetArray.
	jumpTables add: jt.
	^jt
!
instructionCount
	| n |
	n := 0.
	blocks do: [:b | n := n + b phis size + b instructions size].
	^n
!
rebuildCFGEdges
	"Recompute predecessors and successors from block terminators."
	blocks do: [:b | b clearEdges].
	blocks do: [:b |
		b terminatorTargets do: [:t |
			(b successors identityIncludes: t) ifFalse: [b successors add: t].
			(t predecessors identityIncludes: b) ifFalse: [t predecessors add: b]]]
! !

!LTCBlock class methodsFor: 'instance creation'!
id: anInteger name: aString function: anLTCFunction
	^self new setId: anInteger name: aString function: anLTCFunction
! !

!LTCBlock methodsFor: 'initialization'!
setId: anInteger name: aString function: anLTCFunction
	id := anInteger.
	name := aString.
	function := anLTCFunction.
	phis := OrderedCollection new.
	instructions := OrderedCollection new.
	predecessors := OrderedCollection new.
	successors := OrderedCollection new.
	domChildren := OrderedCollection new.
	rpoIndex := 0.
	loopDepth := 0.
	isCold := false.
	sealed := false.
	incompletePhis := Dictionary new.
	varDefs := Dictionary new
! !

!LTCBlock methodsFor: 'accessing'!
id
	^id
!
name
	^name
!
function
	^function
!
phis
	^phis
!
instructions
	^instructions
!
instructions: aCollection
	instructions := aCollection
!
predecessors
	^predecessors
!
successors
	^successors
!
idom
	^idom
!
idom: aBlock
	idom := aBlock
!
domChildren
	^domChildren
!
rpoIndex
	^rpoIndex
!
rpoIndex: anInteger
	rpoIndex := anInteger
!
loopDepth
	^loopDepth
!
loopDepth: anInteger
	loopDepth := anInteger
!
isCold
	^isCold
!
isCold: aBoolean
	isCold := aBoolean
!
execCount
	^execCount
!
execCount: anIntegerOrNil
	execCount := anIntegerOrNil
!
prependInsts: anArray
	| newInsts |
	newInsts := OrderedCollection new: instructions size + anArray size.
	anArray do: [:inst |
		inst block: self.
		newInsts add: inst].
	newInsts addAll: instructions.
	instructions := newInsts
!
sealed
	^sealed
!
sealed: aBoolean
	sealed := aBoolean
!
incompletePhis
	^incompletePhis
!
varDefs
	^varDefs
!
clearEdges
	predecessors := OrderedCollection new.
	successors := OrderedCollection new
!
clearDominators
	idom := nil.
	domChildren := OrderedCollection new.
	rpoIndex := 0.
	loopDepth := 0
! !

!LTCBlock methodsFor: 'instructions'!
addInst: anInst
	anInst block: self.
	instructions add: anInst.
	^anInst
!
addInstBeforeTerminator: anInst
	anInst block: self.
	self isTerminated
		ifTrue: [instructions add: anInst beforeIndex: instructions size]
		ifFalse: [instructions add: anInst].
	^anInst
!
addPhi: aPhiInst
	aPhiInst block: self.
	phis add: aPhiInst.
	^aPhiInst
!
terminator
	instructions isEmpty ifTrue: [^nil].
	instructions last isTerminator ifTrue: [^instructions last].
	^nil
!
isTerminated
	^self terminator notNil
!
terminatorTargets
	| term |
	term := self terminator.
	term isNil ifTrue: [^#()].
	term op == #br ifTrue: [^Array with: term aux].
	term op == #cbr ifTrue: [^Array with: (term aux at: 1) with: (term aux at: 2)].
	term op == #switch ifTrue: [
		| targets |
		targets := OrderedCollection new.
		(term aux at: 1) do: [:assoc | targets add: assoc value].
		targets add: (term aux at: 2).
		^targets asArray].
	term op == #computedGoto ifTrue: [
		| seen targets |
		seen := IdentitySet new.
		targets := OrderedCollection new.
		term aux targetBlocks do: [:t |
			(seen includes: t) ifFalse: [seen add: t. targets add: t]].
		^targets asArray].
	^#()
!
addSuccessor: targetBlock
	(successors identityIncludes: targetBlock) ifFalse: [successors add: targetBlock].
	(targetBlock predecessors identityIncludes: self) ifFalse: [targetBlock predecessors add: self]
!
dominates: otherBlock
	| cur |
	cur := otherBlock.
	[cur notNil] whileTrue: [
		cur == self ifTrue: [^true].
		cur == cur idom ifTrue: [^false].
		cur := cur idom].
	^false
! !

!LTCBlock methodsFor: 'printing'!
printOn: aStream
	aStream nextPutAll: 'B'; print: id; nextPut: $(; nextPutAll: name; nextPut: $)
! !

!LTCInst class methodsFor: 'instance creation'!
id: anInteger op: opSymbol type: typeSymbol operands: opArray aux: auxVal
	^self basicNew setId: anInteger op: opSymbol type: typeSymbol operands: opArray aux: auxVal
! !

!LTCInst methodsFor: 'initialization'!
setId: anInteger op: opSymbol type: typeSymbol operands: opArray aux: auxVal
	id := anInteger.
	op := opSymbol.
	type := typeSymbol.
	operands := opArray.
	aux := auxVal.
	pinPriority := 0
! !

!LTCInst methodsFor: 'accessing'!
id
	^id
!
op
	^op
!
op: aSymbol
	op := aSymbol
!
type
	^type
!
type: aSymbol
	type := aSymbol
!
operands
	^operands
!
operands: anArray
	operands := anArray
!
aux
	^aux
!
aux: anObject
	aux := anObject
!
block
	^block
!
block: anLTCBlock
	block := anLTCBlock
!
replacement
	^replacement
!
replaceWith: anotherInst
	| r |
	r := anotherInst resolve.
	r == self ifTrue: [^self].
	replacement := r
!
resolve
	| cur |
	replacement isNil ifTrue: [^self].
	cur := replacement.
	[cur replacement notNil] whileTrue: [cur := cur replacement].
	replacement := cur.
	^cur
!
pinPriority
	^pinPriority
!
pinPriority: anInteger
	pinPriority := anInteger
!
resolveOperands
	1 to: operands size do: [:i |
		| o r |
		o := operands at: i.
		o notNil ifTrue: [
			r := o resolve.
			r == o ifFalse: [operands at: i put: r]]]
! !

!LTCInst methodsFor: 'testing'!
isTerminator
	^op == #br or: [op == #cbr or: [op == #switch or: [op == #computedGoto or: [op == #ret or: [op == #unreachable]]]]]
!
isPhi
	^op == #phi
!
hasSideEffects
	^op == #store or: [op == #writePinned or: [op == #memcpy or: [op == #memsetZero or: [op == #fillWords or: [
		op == #call or: [op == #callIndirect or: [
		op == #atomicLoad or: [op == #atomicStore or: [op == #atomicXchg or: [op == #memBarrier or: [
		op == #cycleCounter or: [self isTerminator]]]]]]]]]]]]
!
isPure
	^self hasSideEffects not and: [op ~~ #load and: [op ~~ #readPinned and: [op ~~ #param and: [op ~~ #phi and: [op ~~ #extractSecond]]]]]
!
isRematerializable
	^op == #constInt or: [op == #globalAddr or: [op == #stringAddr or: [op == #allocaAddr or: [op == #funcAddr or: [op == #jumpTableAddr]]]]]
!
isConstantInt
	^op == #constInt
!
constantValue
	^aux
! !

!LTCInst methodsFor: 'printing'!
printOn: aStream
	aStream nextPut: $v; print: id; nextPut: $(; nextPutAll: op; nextPut: $:; nextPutAll: type; nextPut: $)
! !
