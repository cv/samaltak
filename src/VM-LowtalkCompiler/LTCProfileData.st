Object subclass: #LTCProfileData
	instanceVariableNames: 'fnBlocks fnEntryCounts maxBlockCount hotThreshold'
	classVariableNames: ''
	package: 'VM-LowtalkCompiler'!

LTCProfileData comment: 'I manage native profile-guided optimization (PGO) for LowtalkCompiler: IR basic-block instrumentation, native atexit profile dumper emission, raw counter merging, and profile loading.'!

!LTCProfileData class methodsFor: 'instance creation'!
new
	^super new initialize
!
readFromFile: aPath
	| text prof lines |
	text := File readText: aPath.
	prof := self new.
	lines := text lines.
	lines isEmpty ifTrue: [^prof].
	2 to: lines size do: [:li |
		| line parts fnName nBlocks counts |
		line := (lines at: li) trimBoth.
		line notEmpty ifTrue: [
			parts := line substrings.
			parts size >= 2 ifTrue: [
				fnName := parts at: 1.
				nBlocks := (parts at: 2) asInteger.
				counts := Array new: nBlocks withAll: 0.
				1 to: (nBlocks min: parts size - 2) do: [:i |
					counts at: i put: (parts at: i + 2) asInteger].
				prof setFunction: fnName blockCounts: counts]]].
	prof recomputeThresholds.
	^prof
!
mergeRawFiles: rawPaths metaFile: metaPath toProfile: outPath
	"Merge one or more raw uint64 counter files with metaPath and write a merged LTCProfileData text file."
	| metaLines entries totalCounters totals prof offset |
	metaLines := (File readText: metaPath) lines.
	entries := OrderedCollection new.
	totalCounters := 0.
	metaLines do: [:line |
		| trimmed parts |
		trimmed := line trimBoth.
		trimmed notEmpty ifTrue: [
			parts := trimmed substrings.
			parts size >= 2 ifTrue: [
				| nb |
				nb := (parts at: 2) asInteger.
				entries add: {parts at: 1. nb}.
				totalCounters := totalCounters + nb]]].
	totals := Array new: totalCounters withAll: 0.
	rawPaths do: [:rp |
		| bytes expected |
		bytes := File readBytes: rp.
		expected := totalCounters * 8.
		bytes size >= expected ifTrue: [
			1 to: totalCounters do: [:i |
				| off lo hi val |
				off := (i - 1) * 8 + 1.
				lo := bytes uint32At: off.
				hi := bytes uint32At: off + 4.
				val := lo + (hi bitShift: 32).
				totals at: i put: (totals at: i) + val]]].
	prof := self new.
	offset := 0.
	entries do: [:e |
		| fnName nb counts |
		fnName := e at: 1.
		nb := e at: 2.
		counts := Array new: nb.
		1 to: nb do: [:i | counts at: i put: (totals at: offset + i)].
		offset := offset + nb.
		prof setFunction: fnName blockCounts: counts].
	prof recomputeThresholds.
	prof writeToFile: outPath.
	^prof
! !

!LTCProfileData class methodsFor: 'instrumentation'!
instrumentModule: mod metaFile: metaPath defaultRawPath: rawPath
	"Instrument every post-Pass-1 basic block in mod with a 64-bit counter and emit a pure-IR atexit dumper."
	| metaStream totalCounters ctrGlobal mainFn |
	metaStream := WriteStream on: String new.
	totalCounters := 0.
	mod functions do: [:fn |
		fn blocks notEmpty ifTrue: [
			metaStream nextPutAll: fn name; nextPut: Character space; nextPutAll: fn blocks size printString; nextPut: Character lf.
			totalCounters := totalCounters + fn blocks size]].
	totalCounters = 0 ifTrue: [^0].
	File writeText: metaStream contents to: metaPath.
	ctrGlobal := LTCGlobal name: '__lt_prof_counters' size: totalCounters * 8 alignment: 8 static: true.
	mod addGlobal: ctrGlobal.
	self instrumentAllBlocksIn: mod counterGlobal: '__lt_prof_counters'.
	self emitProfileDumperIn: mod counterGlobal: '__lt_prof_counters' count: totalCounters defaultRawPath: rawPath.
	mainFn := mod functionNamed: 'main'.
	mainFn notNil ifTrue: [
		self registerAtexitIn: mainFn module: mod].
	^totalCounters
!
instrumentAllBlocksIn: mod counterGlobal: globalName
	| counterIdx |
	counterIdx := 0.
	mod functions do: [:fn |
		fn blocks do: [:blk |
			| off addr oldVal one newVal st |
			off := counterIdx * 8.
			addr := fn newInst: #globalAddr type: #ptr operands: #() aux: globalName.
			oldVal := fn newInst: #load type: #u64 operands: {addr} aux: off.
			one := fn newInst: #constInt type: #u64 operands: #() aux: 1.
			newVal := fn newInst: #add type: #u64 operands: {oldVal. one} aux: nil.
			st := fn newInst: #store type: #void operands: {addr. newVal} aux: off.
			blk prependInsts: {addr. oldVal. one. newVal. st}.
			counterIdx := counterIdx + 1]]
!
registerAtexitIn: mainFn module: mod
	| fnPtr callInst |
	mod noteExtern: 'atexit'.
	fnPtr := mainFn newInst: #funcAddr type: #ptr operands: #() aux: '__lt_prof_dump'.
	callInst := mainFn newInst: #call type: #i32 operands: {fnPtr} aux: {'atexit'. false. 1. #(#ptr). false. false}.
	mainFn entryBlock prependInsts: {fnPtr. callInst}
!
emitProfileDumperIn: mod counterGlobal: globalName count: totalCounters defaultRawPath: rawPath
	"Emit static void __lt_prof_dump(void) in pure IR: fopen(getenv('LTC_PROFRAW') or rawPath, 'wb'), fwrite counters, fclose."
	| fn bEntry bDefault bOpen bWrite bDone envStr defStr modeStr envAddr envPath nullPtr isNull defAddr pathPhi modeAddr fp isFpNull ctrAddr elemSz cntVal |
	mod noteExtern: 'getenv'.
	mod noteExtern: 'fopen'.
	mod noteExtern: 'fwrite'.
	mod noteExtern: 'fclose'.
	envStr := mod internString: 'LTC_PROFRAW'.
	defStr := mod internString: rawPath.
	modeStr := mod internString: 'wb'.

	fn := LTCFunction module: mod name: '__lt_prof_dump' returnType: #void paramTypes: #().
	fn isStatic: true.
	bEntry := fn newBlock: 'entry'.
	bDefault := fn newBlock: 'use_default'.
	bOpen := fn newBlock: 'open_file'.
	bWrite := fn newBlock: 'write_data'.
	bDone := fn newBlock: 'done'.

	envAddr := fn newInst: #stringAddr type: #ptr operands: #() aux: envStr.
	envPath := fn newInst: #call type: #ptr operands: {envAddr} aux: {'getenv'. false. 1. #(#ptr). false. false}.
	nullPtr := fn newInst: #constInt type: #ptr operands: #() aux: 0.
	isNull := fn newInst: #icmp type: #bool operands: {envPath. nullPtr} aux: #eq.
	bEntry addInst: envAddr; addInst: envPath; addInst: nullPtr; addInst: isNull.
	bEntry addInst: (fn newInst: #cbr type: #void operands: {isNull} aux: {bDefault. bOpen. #none}).

	defAddr := fn newInst: #stringAddr type: #ptr operands: #() aux: defStr.
	bDefault addInst: defAddr.
	bDefault addInst: (fn newInst: #br type: #void operands: #() aux: bOpen).

	pathPhi := fn newInst: #phi type: #ptr operands: {envPath. defAddr} aux: {bEntry. bDefault}.
	bOpen addPhi: pathPhi.
	modeAddr := fn newInst: #stringAddr type: #ptr operands: #() aux: modeStr.
	fp := fn newInst: #call type: #ptr operands: {pathPhi. modeAddr} aux: {'fopen'. false. 2. #(#ptr #ptr). false. false}.
	isFpNull := fn newInst: #icmp type: #bool operands: {fp. nullPtr} aux: #eq.
	bOpen addInst: modeAddr; addInst: fp; addInst: isFpNull.
	bOpen addInst: (fn newInst: #cbr type: #void operands: {isFpNull} aux: {bDone. bWrite. #unlikely}).

	ctrAddr := fn newInst: #globalAddr type: #ptr operands: #() aux: globalName.
	elemSz := fn newInst: #constInt type: #u64 operands: #() aux: 8.
	cntVal := fn newInst: #constInt type: #u64 operands: #() aux: totalCounters.
	bWrite addInst: ctrAddr; addInst: elemSz; addInst: cntVal.
	bWrite addInst: (fn newInst: #call type: #u64 operands: {ctrAddr. elemSz. cntVal. fp} aux: {'fwrite'. false. 4. #(#ptr #u64 #u64 #ptr). false. false}).
	bWrite addInst: (fn newInst: #call type: #i32 operands: {fp} aux: {'fclose'. false. 1. #(#ptr). false. false}).
	bWrite addInst: (fn newInst: #br type: #void operands: #() aux: bDone).

	bDone addInst: (fn newInst: #ret type: #void operands: #() aux: nil).
	mod addFunction: fn
! !

!LTCProfileData methodsFor: 'initialization'!
initialize
	fnBlocks := Dictionary new.
	fnEntryCounts := Dictionary new.
	maxBlockCount := 0.
	hotThreshold := 100
! !

!LTCProfileData methodsFor: 'accessing'!
setFunction: fnName blockCounts: countsArray
	| maxC |
	fnBlocks at: fnName put: countsArray.
	countsArray notEmpty ifTrue: [
		fnEntryCounts at: fnName put: (countsArray at: 1).
		maxC := 0.
		countsArray do: [:c | c > maxC ifTrue: [maxC := c]].
		maxC > maxBlockCount ifTrue: [maxBlockCount := maxC]]
!
blockCountsFor: fnName
	^fnBlocks at: fnName ifAbsent: [nil]
!
entryCountFor: fnName
	^fnEntryCounts at: fnName ifAbsent: [0]
!
maxBlockCount
	^maxBlockCount
!
hotThreshold
	^hotThreshold
!
recomputeThresholds
	| allCounts |
	maxBlockCount := 0.
	allCounts := OrderedCollection new.
	fnBlocks valuesDo: [:arr |
		arr do: [:c |
			c > 0 ifTrue: [
				allCounts add: c.
				c > maxBlockCount ifTrue: [maxBlockCount := c]]]].
	"Hot threshold: ~0.005% of peak block count, floored at 50."
	hotThreshold := (maxBlockCount // 20000) max: 50
!
writeToFile: aPath
	| out names |
	out := WriteStream on: String new.
	out nextPutAll: 'LTCPROF1'; nextPut: Character lf.
	names := fnBlocks keys asSortedCollection.
	names do: [:fnName |
		| counts |
		counts := fnBlocks at: fnName.
		out nextPutAll: fnName; nextPut: Character space; nextPutAll: counts size printString.
		counts do: [:c |
			out nextPut: Character space; nextPutAll: c printString].
		out nextPut: Character lf].
	File writeText: out contents to: aPath
!
attachToModule: mod
	"Attach collected post-Pass-1 block execution counts onto matching LTCBlocks."
	mod functions do: [:fn |
		| counts |
		counts := self blockCountsFor: fn name.
		(counts notNil and: [counts size = fn blocks size]) ifTrue: [
			1 to: fn blocks size do: [:i |
				(fn blocks at: i) execCount: (counts at: i)]]]
! !
