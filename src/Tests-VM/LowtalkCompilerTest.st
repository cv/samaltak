TestCase subclass: #LowtalkCompilerTest
	instanceVariableNames: ''
	classVariableNames: ''
	package: 'Tests-VM'!

LowtalkCompilerTest comment: 'I test the direct Lowtalk compiler (LowtalkCompiler) for the host (ARM64 Mach-O on macOS, x86-64 ELF on Linux), verifying native code generation, optimization passes, and execution parity with LowtalkSample without invoking a C compiler.'!

!LowtalkCompilerTest methodsFor: 'running'!
timeLimitMilliseconds
	^120000
! !

!LowtalkCompilerTest methodsFor: 'helpers'!
compileDirectAndRun: moduleClasses optimize: optBool arguments: anArray
	| dir exePath compiler run |
	dir := self scratchDirectory.
	exePath := dir , '/program'.
	compiler := LowtalkCompiler new optimize: optBool; yourself.
	compiler compileModules: moduleClasses toExecutable: exePath extraLibs: ''.
	run := OSProcess run: (OSProcess commandFor: (Array with: exePath) , anArray) in: dir.
	^run
!
sampleOutput
	^LowtalkTest new sampleOutput
! !

!LowtalkCompilerTest methodsFor: 'tests'!
canLinkHere
	| proc |
	proc := OSProcess run: 'uname -sm'.
	proc succeeded ifFalse: [^false].
	^#('Linux x86_64' 'Darwin arm64') includes: proc output trimBoth
!
testSampleDirectOptimized
	| run expected |
	"Only where the compiler has a backend and a linker: ARM64 macOS, x86-64 Linux."
	self canLinkHere ifFalse: [^self].
	run := self compileDirectAndRun: {LowtalkSample} optimize: true arguments: #('alpha' 'beta').
	expected := self sampleOutput.
	self assert: run exitCode = 0 description: [run errorOutput].
	self assert: (run output copyFrom: 1 to: expected size) equals: expected.
	self assert: ((run output allButFirst: expected size) beginsWith: 'argc=3 ').
	self assert: ((run output allButFirst: expected size) includesSubstring: '/program')
!
testSampleDirectUnoptimized
	| run expected |
	"Only where the compiler has a backend and a linker: ARM64 macOS, x86-64 Linux."
	self canLinkHere ifFalse: [^self].
	run := self compileDirectAndRun: {LowtalkSample} optimize: false arguments: #().
	expected := self sampleOutput.
	self assert: run exitCode = 0 description: [run errorOutput].
	self assert: (run output copyFrom: 1 to: expected size) equals: expected.
	self assert: ((run output allButFirst: expected size) beginsWith: 'argc=1 ')
!
testSampleDirectPGO
	| dir metaPath rawPath profPath genExe useExe genComp genRun prof useComp useRun expected |
	"Only where the compiler has a backend and a linker: ARM64 macOS, x86-64 Linux."
	self canLinkHere ifFalse: [^self].
	dir := self scratchDirectory.
	metaPath := dir , '/sample.meta'.
	rawPath := dir , '/sample.profraw'.
	profPath := dir , '/sample.profdata'.
	genExe := dir , '/sample-pgo-gen'.
	useExe := dir , '/sample-pgo-use'.
	expected := self sampleOutput.
	genComp := (LowtalkCompiler new profileGenerateMeta: metaPath defaultRaw: rawPath).
	genComp compileModules: {LowtalkSample} toExecutable: genExe extraLibs: ''.
	genRun := OSProcess run: (OSProcess commandFor: {genExe. 'one'}) in: dir.
	self assert: genRun exitCode = 0 description: [genRun errorOutput].
	self assert: (genRun output copyFrom: 1 to: expected size) equals: expected.
	prof := LTCProfileData mergeRawFiles: {rawPath} metaFile: metaPath toProfile: profPath.
	self assert: (prof entryCountFor: 'main') > 0.
	useComp := (LowtalkCompiler new profileUse: profPath).
	useComp compileModules: {LowtalkSample} toExecutable: useExe extraLibs: ''.
	useRun := OSProcess run: (OSProcess commandFor: {useExe. 'one'}) in: dir.
	self assert: useRun exitCode = 0 description: [useRun errorOutput].
	self assert: (useRun output copyFrom: 1 to: expected size) equals: expected.
	self assert: ((useRun output allButFirst: expected size) beginsWith: 'argc=2 ')
!
testObjectFileHeader
	"The host's object format: Mach-O ARM64 on macOS, ELF x86-64 relocatable on Linux."
	| dir objPath size bytes |
	dir := self scratchDirectory.
	objPath := dir , '/sample.o'.
	size := LowtalkCompiler compileModules: {LowtalkSample} toObjectFile: objPath.
	self assert: size > 256.
	bytes := File readBytes: objPath.
	self assert: bytes size equals: size.
	LowtalkCompiler hostABI isDarwin
		ifTrue: [
			self assert: (bytes uint32At: 1) equals: 16rFEEDFACF.
			self assert: (bytes uint32At: 5) equals: 16r0100000C.
			self assert: (bytes uint32At: 13) equals: 1]
		ifFalse: [
			self assert: (bytes copyFrom: 1 to: 4) equals: #[16r7F 16r45 16r4C 16r46].
			self assert: (bytes at: 5) equals: 2.
			self assert: (bytes uint16At: 17) equals: 1.
			self assert: (bytes uint16At: 19) equals: 62]
!
testAmd64ImmediateEncoding
	"x86-64 immediates: any value at 32 bits and below, a sign-extended imm32 at 64 bits."
	| lower |
	lower := LTCAmd64Lower new.
	self assert: (lower immFor: 16rFFFFFFFF width: #w) equals: -1.
	self assert: (lower immFor: 200 width: #b) equals: -56.
	self assert: (lower immFor: 16r7FFFFFFF width: #x) equals: 16r7FFFFFFF.
	self assert: (lower immFor: -16r80000000 width: #x) equals: -16r80000000.
	self assert: (lower immFor: 16r80000000 width: #x) isNil.
	self assert: (lower immFor: 16rFFFFFFFFFFFFFFFF width: #x) equals: -1
!
testLogicalImmediateEncoding
	"Valid ARM64 bitmask immediates encode cleanly; 0, all-ones, and non-repeating patterns answer nil."
	self assert: (LTCArm64Lower encodeLogicalImm: 1 is64: true) notNil.
	self assert: (LTCArm64Lower encodeLogicalImm: 7 is64: true) notNil.
	self assert: (LTCArm64Lower encodeLogicalImm: 16rFFFF is64: true) notNil.
	self assert: (LTCArm64Lower encodeLogicalImm: 16rFF00FF00 is64: false) notNil.
	self assert: (LTCArm64Lower encodeLogicalImm: 16r5555555555555555 is64: true) notNil.
	self assert: (LTCArm64Lower encodeLogicalImm: 16rFFFFFFFE is64: false) notNil.
	self assert: (LTCArm64Lower encodeLogicalImm: 0 is64: true) isNil.
	self assert: (LTCArm64Lower encodeLogicalImm: 0 is64: false) isNil.
	self assert: (LTCArm64Lower encodeLogicalImm: -1 is64: true) isNil.
	self assert: (LTCArm64Lower encodeLogicalImm: 16rFFFFFFFF is64: false) isNil.
	self assert: (LTCArm64Lower encodeLogicalImm: 5 is64: true) isNil
!
testOptimizerDeadFunctionElimination
	| mod mainFn deadFn expFn b c |
	mod := LTCModule abi: LTCPlatformABI darwinArm64.
	mainFn := LTCFunction module: mod name: 'main' returnType: #i32 paramTypes: #().
	b := mainFn newBlock: 'entry'.
	c := mainFn newInst: #constInt type: #i32 operands: #() aux: 0.
	b addInst: c.
	b addInst: (mainFn newInst: #ret type: #void operands: {c} aux: nil).
	mod addFunction: mainFn.

	deadFn := LTCFunction module: mod name: 'unused_helper' returnType: #i64 paramTypes: #().
	deadFn isStatic: true.
	b := deadFn newBlock: 'entry'.
	c := deadFn newInst: #constInt type: #i64 operands: #() aux: 7.
	b addInst: c.
	b addInst: (deadFn newInst: #ret type: #void operands: {c} aux: nil).
	mod addFunction: deadFn.

	expFn := LTCFunction module: mod name: 'exported_helper' returnType: #i64 paramTypes: #().
	expFn isStatic: false; isExport: true.
	b := expFn newBlock: 'entry'.
	c := expFn newInst: #constInt type: #i64 operands: #() aux: 9.
	b addInst: c.
	b addInst: (expFn newInst: #ret type: #void operands: {c} aux: nil).
	mod addFunction: expFn.

	LTCOptimizer optimize: mod.
	self assert: (mod functionNamed: 'main') notNil.
	self assert: (mod functionNamed: 'exported_helper') notNil.
	self assert: (mod functionNamed: 'unused_helper') isNil
!
testOptimizerConstantFoldingAndDCE
	| mod fn b c20 c22 c1 sum prod dead retInst |
	mod := LTCModule abi: LTCPlatformABI darwinArm64.
	fn := LTCFunction module: mod name: 'main' returnType: #i64 paramTypes: #().
	b := fn newBlock: 'entry'.
	c20 := fn newInst: #constInt type: #i64 operands: #() aux: 20.
	c22 := fn newInst: #constInt type: #i64 operands: #() aux: 22.
	c1 := fn newInst: #constInt type: #i64 operands: #() aux: 1.
	sum := fn newInst: #add type: #i64 operands: {c20. c22} aux: nil.
	prod := fn newInst: #mul type: #i64 operands: {sum. c1} aux: nil.
	dead := fn newInst: #add type: #i64 operands: {c20. c20} aux: nil.
	retInst := fn newInst: #ret type: #void operands: {prod} aux: nil.
	b addInst: c20; addInst: c22; addInst: c1; addInst: sum; addInst: prod; addInst: dead; addInst: retInst.
	mod addFunction: fn.

	LTCOptimizer optimize: mod.
	self assert: (fn entryBlock instructions noneSatisfy: [:inst | inst == dead]).
	self assert: fn entryBlock terminator op equals: #ret.
	self assert: fn entryBlock terminator operands first resolve isConstantInt.
	self assert: fn entryBlock terminator operands first resolve constantValue equals: 42
! !
