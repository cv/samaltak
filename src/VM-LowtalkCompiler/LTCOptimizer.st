Object subclass: #LTCOptimizer
	instanceVariableNames: 'module'
	classVariableNames: ''
	package: 'VM-LowtalkCompiler'!

LTCOptimizer comment: 'I optimize an LTCModule in SSA IR form: whole-program inlining (LTO), CFG simplification, constant folding, algebraic simplification, strength reduction, offset folding into loads/stores, dominator-tree GVN, local load/store and pinned-register forwarding, LICM, worklist DCE, and hot/cold block layout.'!

!LTCOptimizer class methodsFor: 'optimizing'!
optimize: anLTCModule
	^self new optimizeModule: anLTCModule
! !

!LTCOptimizer methodsFor: 'pipeline'!
optimizeModule: anLTCModule
	module := anLTCModule.
	"Pass 1: quick local simplification + DCE on all functions so size estimates for inlining are accurate."
	module functions do: [:fn |
		self simplifyFunction: fn].
	"Pass 2: size-aware whole-program function inlining (LTO)."
	self inlineSmallFunctions.
	"Pass 2.5: drop static functions that became unreachable after inlining."
	self eliminateDeadFunctions.
	"Pass 3: full optimization pipeline on every remaining function."
	module functions do: [:fn |
		self optimizeFunction: fn].
	"Pass 4: drop any further static functions made dead by constant folding / DCE."
	self eliminateDeadFunctions.
	^module
!
simplifyFunction: fn
	fn blocks isEmpty ifTrue: [^self].
	self resolveAllOperands: fn.
	self removeUnreachableBlocks: fn.
	self simplifyInstructions: fn.
	self localForwarding: fn.
	self deadCodeElimination: fn.
	self cleanupCFG: fn
!
optimizeFunction: fn
	fn blocks isEmpty ifTrue: [^self].
	self resolveAllOperands: fn.
	self removeUnreachableBlocks: fn.
	self simplifyInstructions: fn.
	self localForwarding: fn.
	self deadCodeElimination: fn.
	self cleanupCFG: fn.
	self computeDominators: fn.
	self computeLoopDepths: fn.
	self hoistLoopInvariants: fn.
	self dominatorGVN: fn.
	self simplifyInstructions: fn.
	self localForwarding: fn.
	self deadCodeElimination: fn.
	self cleanupCFG: fn.
	self simplifyInstructions: fn.
	self deadCodeElimination: fn.
	self mergeIdenticalColdBlocks: fn.
	self computeDominators: fn.
	self computeLoopDepths: fn.
	self orderBlocksHotCold: fn
! !

!LTCOptimizer methodsFor: 'whole-program inlining'!
computeAddrTakenFunctions
	| taken |
	taken := Set new.
	module globals do: [:g |
		g relocations do: [:rel |
			(rel at: 3) ~~ #string ifTrue: [taken add: (rel at: 2)]]].
	module functions do: [:fn |
		fn blocks do: [:b |
			b instructions do: [:inst |
				inst op == #funcAddr ifTrue: [taken add: inst aux]]]].
	^taken
!
functionHasLoop: fn
	"Return true iff fn's CFG contains a real cycle (DFS back-edge to an active gray block)."
	| state stack |
	fn blocks size <= 1 ifTrue: [
		fn blocks isEmpty ifTrue: [^false].
		^fn blocks first terminatorTargets identityIncludes: fn blocks first].
	"state: 1 = gray (on DFS stack), 2 = black (finished)"
	state := IdentityDictionary new: fn blocks size * 2.
	stack := OrderedCollection new.
	stack add: {fn entryBlock. 1}.
	state at: fn entryBlock put: 1.
	[stack isEmpty] whileFalse: [
		| top b idx targets |
		top := stack last.
		b := top at: 1.
		idx := top at: 2.
		targets := b terminatorTargets.
		idx <= targets size
			ifTrue: [
				| t st |
				top at: 2 put: idx + 1.
				t := targets at: idx.
				st := state at: t ifAbsent: [0].
				st = 1 ifTrue: [^true].
				st = 0 ifTrue: [
					state at: t put: 1.
					stack add: {t. 1}]]
			ifFalse: [
				state at: b put: 2.
				stack removeLast]].
	^false
!
functionHasNoReturnCall: fn
	fn blocks do: [:b |
		b instructions do: [:inst |
			((inst op == #call and: [(inst aux at: 6) == true]) or: [
				inst op == #callIndirect and: [(inst aux at: 2) == true]]) ifTrue: [^true]]].
	^false
!
isColdOrRareName: name
	^((name beginsWith: 'fatal_') or: [
		(name beginsWith: 'print_') or: [
			(name beginsWith: 'trace_') or: [
				(name beginsWith: 'verify_') or: [
					(name beginsWith: 'dump_') or: [
						(name beginsWith: 'describe_') or: [
							(name endsWith: '_slow') or: [
								name = 'alloc_old' or: [name = 'alloc_old_try' or: [name = 'alloc_sample_hit']]]]]]]]])
!
isColdCallerName: name
	(self isColdOrRareName: name) ifTrue: [^true].
	^name = 'main' or: [
		name = 'prim_quit' or: [
			name = 'prim_vm_banner' or: [
				(name beginsWith: 'prim_jit_') or: [
					(name beginsWith: 'prim_flush_') or: [
						(name beginsWith: 'samaltak_') or: [
							(name beginsWith: 'ffi_approved_') or: [
								(name beginsWith: 'shutdown_')]]]]]]]
!
isHotVMCaller: caller
	| name |
	caller isInterpreter ifTrue: [^true].
	name := caller name.
	(self isColdCallerName: name) ifTrue: [^false].
	^(name beginsWith: 'prim_') or: [
		(name beginsWith: 'scav_') or: [
			(name beginsWith: 'gc_') or: [
				name = 'scavenge' or: [
					name = 'instantiate' or: [
						name = 'alloc_obj' or: [
							name = 'alloc_context' or: [
								name = 'float_oop' or: [
									name = 'lookup_method' or: [
										name = 'fill_cache']]]]]]]]]
!
isHotAllocHelper: name
	^name = 'alloc_obj' or: [name = 'instantiate']
!
isHotPredicateHelper: name
	^name = 'is_float' or: [
		name = 'float_val' or: [
			name = 'is_married' or: [
				name = 'class_of' or: [
					name = 'indexable_size' or: [
						name = 'scav_copy' or: [
							name = 'byte_size' or: [
								name = 'object_memory_special']]]]]]]
!
inlineSmallFunctions
	| callCounts addrTaken smallSet singleSet hotMediumSet |
	callCounts := Dictionary new.
	module functions do: [:fn |
		fn blocks do: [:b |
			b instructions do: [:inst |
				inst op == #call ifTrue: [
					| target |
					target := inst aux at: 1.
					callCounts at: target put: (callCounts at: target ifAbsent: [0]) + 1]]]].
	addrTaken := self computeAddrTakenFunctions.
	smallSet := IdentitySet new.
	singleSet := IdentitySet new.
	hotMediumSet := IdentitySet new.
	module functions do: [:fn |
		| c isSingle hasLoop hasNR sz |
		c := callCounts at: fn name ifAbsent: [0].
		isSingle := c = 1 and: [fn isStatic and: [fn isExport not and: [(addrTaken includes: fn name) not]]].
		hasLoop := self functionHasLoop: fn.
		hasNR := self functionHasNoReturnCall: fn.
		(self canBeInlined: fn callCount: c isSingleStatic: isSingle hasLoop: hasLoop hasNoReturn: hasNR) ifTrue: [
			sz := fn instructionCount.
			isSingle
				ifTrue: [singleSet add: fn]
				ifFalse: [
					(sz <= 35 and: [hasLoop not])
						ifTrue: [smallSet add: fn]
						ifFalse: [hotMediumSet add: fn]]]].
	"Round 1: inline tiny & size-budgeted small helpers (<= 35 insts, no loops) first."
	smallSet notEmpty ifTrue: [
		module functions do: [:caller |
			self inlineInto: caller candidates: smallSet singleStatic: singleSet maxCalleeSize: 38]].
	"Round 2: inline single-caller static functions (zero net code size) + hot helpers into targeted callers."
	hotMediumSet addAll: singleSet.
	hotMediumSet addAll: smallSet.
	hotMediumSet notEmpty ifTrue: [
		module functions do: [:caller |
			self inlineInto: caller candidates: hotMediumSet singleStatic: singleSet maxCalleeSize: 450]]
!
canBeInlined: fn callCount: count isSingleStatic: isSingle hasLoop: hasLoop hasNoReturn: hasNR
	| sz name |
	fn blocks isEmpty ifTrue: [^false].
	fn isInterpreter ifTrue: [^false].
	fn isNoReturn ifTrue: [^false].
	fn jumpTables notEmpty ifTrue: [^false].
	count = 0 ifTrue: [^false].
	name := fn name.
	name = 'main' ifTrue: [^false].
	(self isColdOrRareName: name) ifTrue: [^false].
	"Avoid inlining recursive functions (direct self-recursion)."
	fn blocks do: [:b |
		b instructions do: [:inst |
			(inst op == #call and: [(inst aux at: 1) = name]) ifTrue: [^false]]].
	sz := fn instructionCount.
	"Single-caller static non-address-taken functions shrink code size when their dead copy is eliminated."
	(isSingle and: [sz <= 450]) ifTrue: [^true].
	"Never duplicate functions containing noreturn/fatal calls across multiple callers."
	hasNR ifTrue: [^false].
	"Ultra-hot allocation fast paths and VM predicates: selectively inlined into hot callers only."
	((self isHotAllocHelper: name) and: [sz <= 165]) ifTrue: [^true].
	((self isHotPredicateHelper: name) and: [sz <= 80]) ifTrue: [^true].
	"Never duplicate loop-containing functions across many callers."
	hasLoop ifTrue: [^sz <= 24 and: [count <= 3]].
	"Tiny leaf/straight-line helpers: size-neutral or shrinking."
	sz <= 18 ifTrue: [^true].
	"Small helpers: tightly bound total code growth across all call sites."
	(sz <= 35 and: [(sz - 8) * count <= 360]) ifTrue: [^true].
	"Medium straight-line helpers with very few call sites."
	(sz <= 90 and: [count <= 3]) ifTrue: [^true].
	^false
!
inlineInto: caller candidates: inlineable singleStatic: singleSet maxCalleeSize: calleeLimit
	| callerSize maxSize isColdCaller isHugeCaller isHotCaller changed |
	caller blocks isEmpty ifTrue: [^self].
	callerSize := caller instructionCount.
	isColdCaller := self isColdCallerName: caller name.
	isHugeCaller := callerSize > 2500 and: [caller isInterpreter not].
	isHotCaller := self isHotVMCaller: caller.
	maxSize := caller isInterpreter
		ifTrue: [callerSize + 2500]
		ifFalse: [isHugeCaller ifTrue: [callerSize + 800] ifFalse: [4500]].
	callerSize >= maxSize ifTrue: [^self].
	changed := false.
	1 to: caller blocks size do: [:bi |
		| blk idx |
		bi <= caller blocks size ifTrue: [
			blk := caller blocks at: bi.
			idx := 1.
			[idx <= blk instructions size and: [callerSize < maxSize]] whileTrue: [
				| inst |
				inst := blk instructions at: idx.
				(inst op == #call and: [inst replacement isNil])
					ifTrue: [
						| callee cSz isSingle allow |
						callee := module functionNamed: (inst aux at: 1).
						(callee notNil and: [callee ~~ caller and: [(inlineable includes: callee) and: [
							callee paramTypes size = inst operands size]]])
							ifTrue: [
								cSz := callee instructionCount.
								isSingle := singleSet includes: callee.
								allow := cSz <= calleeLimit.
								allow ifTrue: [
									isSingle
										ifTrue: [
											"Avoid bloating giant switch functions like emit_node with big single-callers that hurt regalloc."
											(isHugeCaller and: [cSz > 80]) ifTrue: [allow := false]]
										ifFalse: [
											"Non-single callees duplicate code: be selective by caller context."
											blk isCold ifTrue: [allow := cSz <= 12].
											isColdCaller ifTrue: [allow := cSz <= 12].
											caller isInterpreter ifTrue: [allow := cSz <= 45].
											isHugeCaller ifTrue: [allow := cSz <= 16].
											(self isHotPredicateHelper: callee name) ifTrue: [
												allow := isHotCaller and: [blk isCold not and: [cSz <= 85]]].
											(self isHotAllocHelper: callee name) ifTrue: [
												allow := (blk isCold not) and: [
													#('prim_basic_new_size' 'instantiate' 'prim_clone' 'prim_copy' 'alloc_context' 'float_oop') includes: caller name]]]].
								allow
									ifTrue: [
										self inlineCall: inst atIndex: idx inBlock: blk of: caller callee: callee.
										callerSize := callerSize + cSz.
										changed := true.
										"blk was split at idx; stop scanning this block (continuation block will be scanned later)."
										idx := blk instructions size + 1]
									ifFalse: [idx := idx + 1]]
							ifFalse: [idx := idx + 1]]
					ifFalse: [idx := idx + 1]]]].
	changed ifTrue: [
		caller rebuildCFGEdges.
		self simplifyFunction: caller]
!
eliminateDeadFunctions
	| reachable work |
	reachable := IdentitySet new.
	work := OrderedCollection new.
	"Seed roots: non-static, exported, main, and any function referenced by global data relocations."
	module functions do: [:fn |
		(fn isStatic not or: [fn isExport or: [fn name = 'main']]) ifTrue: [
			(reachable includes: fn) ifFalse: [
				reachable add: fn.
				work add: fn]]].
	module globals do: [:g |
		g relocations do: [:rel |
			(rel at: 3) ~~ #string ifTrue: [
				| target |
				target := module functionNamed: (rel at: 2).
				(target notNil and: [(reachable includes: target) not]) ifTrue: [
					reachable add: target.
					work add: target]]]].
	"BFS across direct calls and funcAddr references."
	[work isEmpty] whileFalse: [
		| fn |
		fn := work removeLast.
		fn blocks do: [:b |
			b instructions do: [:inst |
				| op targetName target |
				op := inst op.
				targetName := op == #call
					ifTrue: [inst aux at: 1]
					ifFalse: [op == #funcAddr ifTrue: [inst aux] ifFalse: [nil]].
				targetName notNil ifTrue: [
					target := module functionNamed: targetName.
					(target notNil and: [(reachable includes: target) not]) ifTrue: [
						reachable add: target.
						work add: target]]]]].
	reachable size < module functions size ifTrue: [
		module pruneFunctions: reachable]
!
coldBlockSignature: aBlock
	"Return a canonical key string if aBlock is a self-contained cold noreturn/unreachable block, or nil otherwise."
	| instIndex s |
	aBlock phis isEmpty ifFalse: [^nil].
	aBlock terminatorTargets isEmpty ifFalse: [^nil].
	aBlock instructions isEmpty ifTrue: [^nil].
	instIndex := IdentityDictionary new: aBlock instructions size * 2.
	aBlock instructions doWithIndex: [:inst :i | instIndex at: inst put: i].
	s := WriteStream on: String new.
	aBlock instructions do: [:inst |
		| op aux |
		op := inst op.
		(#(#allocaAddr #phi #callIndirect #jumpTableAddr #param) includes: op) ifTrue: [^nil].
		s nextPutAll: op asString; nextPut: $:; nextPutAll: inst type asString; nextPut: $(.
		inst operands do: [:o |
			| r idx |
			r := o resolve.
			idx := instIndex at: r ifAbsent: [0].
			idx = 0 ifTrue: [^nil].
			s nextPutAll: idx printString; nextPut: $,].
		s nextPut: $).
		aux := inst aux.
		op == #call
			ifTrue: [s nextPutAll: (aux at: 1); nextPut: $;]
			ifFalse: [
				op == #globalAddr
					ifTrue: [s nextPutAll: (aux isString ifTrue: [aux] ifFalse: [aux name]); nextPut: $;]
					ifFalse: [
						(op == #constInt or: [op == #constFloat or: [op == #stringAddr or: [op == #load or: [op == #store or: [op == #funcAddr]]]]])
							ifTrue: [s nextPutAll: aux printString; nextPut: $;]
							ifFalse: [
								aux notNil ifTrue: [s nextPutAll: aux printString; nextPut: $;]]]]].
	^s contents
!
mergeIdenticalColdBlocks: fn
	| seen remap changed |
	fn blocks size <= 3 ifTrue: [^self].
	seen := Dictionary new.
	remap := IdentityDictionary new.
	fn blocks do: [:b |
		| term hasNR |
		b ~~ fn entryBlock ifTrue: [
			term := b terminator.
			hasNR := (term notNil and: [term op == #unreachable]) or: [
				b instructions anySatisfy: [:inst | inst op == #call and: [(inst aux at: 6) == true]]].
			hasNR ifTrue: [
				| sig |
				sig := self coldBlockSignature: b.
				sig notNil ifTrue: [
					| canon |
					canon := seen at: sig ifAbsent: [nil].
					canon isNil
						ifTrue: [seen at: sig put: b]
						ifFalse: [remap at: b put: canon]]]]].
	remap isEmpty ifTrue: [^self].
	changed := false.
	fn blocks do: [:b |
		(remap includesKey: b) ifFalse: [
			| term |
			term := b terminator.
			term notNil ifTrue: [
				term op == #br ifTrue: [
					| r |
					r := remap at: term aux ifAbsent: [nil].
					r notNil ifTrue: [term aux: r. changed := true]].
				term op == #cbr ifTrue: [
					| r1 r2 |
					r1 := remap at: (term aux at: 1) ifAbsent: [nil].
					r2 := remap at: (term aux at: 2) ifAbsent: [nil].
					r1 notNil ifTrue: [term aux at: 1 put: r1. changed := true].
					r2 notNil ifTrue: [term aux at: 2 put: r2. changed := true]].
				term op == #switch ifTrue: [
					| cases defR |
					cases := term aux at: 1.
					cases do: [:pair |
						| r |
						r := remap at: pair value ifAbsent: [nil].
						r notNil ifTrue: [pair value: r. changed := true]].
					defR := remap at: (term aux at: 2) ifAbsent: [nil].
					defR notNil ifTrue: [term aux at: 2 put: defR. changed := true]]]]].
	fn jumpTables do: [:jt |
		1 to: jt targetBlocks size do: [:i |
			| r |
			r := remap at: (jt targetBlocks at: i) ifAbsent: [nil].
			r notNil ifTrue: [jt targetBlocks at: i put: r. changed := true]]].
	changed ifTrue: [
		fn rebuildCFGEdges.
		self removeUnreachableBlocks: fn]
!
inlineCall: callInst atIndex: callIdx inBlock: callBlock of: caller callee: callee
	| contBlock tailInsts allocaMap blockMap valMap retVals retBlocks |
	contBlock := caller newBlock: 'inl_cont'.
	"Move instructions after callIdx into contBlock."
	tailInsts := OrderedCollection new.
	callIdx + 1 to: callBlock instructions size do: [:i |
		| ti |
		ti := callBlock instructions at: i.
		ti block: contBlock.
		tailInsts add: ti].
	callBlock instructions: (callBlock instructions copyFrom: 1 to: callIdx - 1).
	contBlock instructions: tailInsts.
	"Update any phis in old successors of callBlock to reference contBlock instead of callBlock."
	contBlock terminatorTargets do: [:succ |
		succ phis do: [:phi |
			1 to: phi aux size do: [:pi |
				(phi aux at: pi) == callBlock ifTrue: [phi aux at: pi put: contBlock]]]].
	"Clone callee allocas into caller."
	allocaMap := IdentityDictionary new.
	callee allocas do: [:al |
		allocaMap at: al put: (caller newAlloca: 'inl_' , al name size: al byteSize alignment: al alignment)].
	"Clone callee blocks."
	blockMap := IdentityDictionary new.
	callee blocks do: [:cb |
		| nb |
		nb := caller newBlock: 'inl_' , cb name.
		nb isCold: cb isCold.
		blockMap at: cb put: nb].
	"Map callee params to call operands."
	valMap := IdentityDictionary new.
	callee params doWithIndex: [:p :i |
		valMap at: p put: (callInst operands at: i) resolve].
	"First pass: create cloned phis and instructions."
	retVals := OrderedCollection new.
	retBlocks := OrderedCollection new.
	callee blocks do: [:cb |
		| nb |
		nb := blockMap at: cb.
		cb phis do: [:phi |
			| nphi |
			nphi := caller newInst: #phi type: phi type operands: (Array new: phi operands size) aux: (Array new: phi aux size).
			nb addPhi: nphi.
			valMap at: phi put: nphi].
		cb instructions do: [:ci |
			ci op == #param
				ifFalse: [
					ci op == #ret
						ifTrue: [
							ci operands notEmpty ifTrue: [
								retVals add: ci operands first.
								retBlocks add: nb].
							nb addInst: (caller newInst: #br type: #void operands: #() aux: contBlock)]
						ifFalse: [
							| newAux ninst |
							newAux := self cloneAux: ci aux op: ci op allocaMap: allocaMap blockMap: blockMap.
							ninst := caller newInst: ci op type: ci type operands: (Array new: ci operands size) aux: newAux.
							nb addInst: ninst.
							valMap at: ci put: ninst]]]].
	"Second pass: fill in mapped operands and phi predecessor blocks."
	callee blocks do: [:cb |
		cb phis do: [:phi |
			| nphi |
			nphi := valMap at: phi.
			1 to: phi operands size do: [:i |
				nphi operands at: i put: (valMap at: (phi operands at: i) resolve ifAbsent: [(phi operands at: i) resolve])].
			1 to: phi aux size do: [:i |
				nphi aux at: i put: (blockMap at: (phi aux at: i))]].
		cb instructions do: [:ci |
			(ci op ~~ #param and: [ci op ~~ #ret]) ifTrue: [
				| ninst |
				ninst := valMap at: ci.
				1 to: ci operands size do: [:i |
					| orig |
					orig := (ci operands at: i) resolve.
					ninst operands at: i put: (valMap at: orig ifAbsent: [orig])]]]].
	"Branch callBlock to cloned callee entry."
	callBlock addInst: (caller newInst: #br type: #void operands: #() aux: (blockMap at: callee entryBlock)).
	"Resolve return value of callInst."
	callInst type ~~ #void ifTrue: [
		retVals size = 1
			ifTrue: [
				| rv |
				rv := valMap at: retVals first resolve ifAbsent: [retVals first resolve].
				callInst replaceWith: rv]
			ifFalse: [
				retVals size > 1 ifTrue: [
					| mappedVals rphi |
					mappedVals := retVals collect: [:rv | valMap at: rv resolve ifAbsent: [rv resolve]].
					rphi := caller newInst: #phi type: callInst type operands: mappedVals asArray aux: retBlocks asArray.
					contBlock addPhi: rphi.
					callInst replaceWith: rphi]]]
!
cloneAux: aux op: op allocaMap: allocaMap blockMap: blockMap
	op == #allocaAddr ifTrue: [^allocaMap at: aux].
	op == #br ifTrue: [^blockMap at: aux].
	op == #cbr ifTrue: [^{blockMap at: (aux at: 1). blockMap at: (aux at: 2). aux at: 3}].
	op == #switch ifTrue: [
		| newCases |
		newCases := (aux at: 1) collect: [:assoc | assoc key -> (blockMap at: assoc value)].
		^{newCases. blockMap at: (aux at: 2)}].
	^aux
! !

!LTCOptimizer methodsFor: 'cfg cleanup'!
resolveAllOperands: fn
	fn blocks do: [:b |
		b phis do: [:p | p resolveOperands].
		b instructions do: [:inst | inst resolveOperands]]
!
removeUnreachableBlocks: fn
	| visited stack order |
	fn blocks isEmpty ifTrue: [^self].
	fn rebuildCFGEdges.
	visited := IdentitySet new.
	stack := OrderedCollection with: fn entryBlock.
	visited add: fn entryBlock.
	[stack isEmpty] whileFalse: [
		| b |
		b := stack removeLast.
		b successors do: [:s |
			(visited includes: s) ifFalse: [
				visited add: s.
				stack add: s]]].
	visited size < fn blocks size ifTrue: [
		order := fn blocks select: [:b | visited includes: b].
		fn blocks: order.
		fn rebuildCFGEdges].
	"Always prune dead predecessor entries from phis (a folded branch can drop an edge without making any block unreachable)."
	fn blocks do: [:b |
		self pruneDeadPhiInputs: b liveBlocks: visited]
!
pruneDeadPhiInputs: block liveBlocks: liveSet
	| newPhis |
	block phis isEmpty ifTrue: [^self].
	newPhis := OrderedCollection new.
	block phis do: [:phi |
		| keptVals keptBlks |
		keptVals := OrderedCollection new.
		keptBlks := OrderedCollection new.
		1 to: phi aux size do: [:i |
			| pred |
			pred := phi aux at: i.
			((liveSet includes: pred) and: [block predecessors identityIncludes: pred]) ifTrue: [
				keptVals add: (phi operands at: i) resolve.
				keptBlks add: pred]].
		keptVals size = 1
			ifTrue: [phi replaceWith: keptVals first]
			ifFalse: [
				keptVals size > 1 ifTrue: [
					| trivial |
					trivial := self checkTrivialPhi: phi values: keptVals.
					trivial notNil
						ifTrue: [phi replaceWith: trivial]
						ifFalse: [
							phi operands: keptVals asArray.
							phi aux: keptBlks asArray.
							newPhis add: phi]]]].
	block phis removeAll; addAll: newPhis
!
checkTrivialPhi: phi values: vals
	| same |
	same := nil.
	vals do: [:v |
		| rv |
		rv := v resolve.
		(rv == phi or: [rv == same]) ifFalse: [
			same notNil ifTrue: [^nil].
			same := rv]].
	^same
!
cleanupCFG: fn
	| changed iter |
	fn blocks isEmpty ifTrue: [^self].
	iter := 0.
	changed := true.
	[changed and: [iter < 8]] whileTrue: [
		changed := false.
		iter := iter + 1.
		self resolveAllOperands: fn.
		"1. Fold constant cbr / switch, peel zext(bool), fold xor(bool, 1), and same-target cbr."
		fn blocks do: [:b |
			| term |
			term := b terminator.
			term notNil ifTrue: [
				term op == #cbr ifTrue: [
					| cond tB fB |
					cond := term operands first resolve.
					tB := term aux at: 1.
					fB := term aux at: 2.
					(cond op == #zext and: [cond operands first resolve type == #bool]) ifTrue: [
						cond := cond operands first resolve.
						term operands at: 1 put: cond.
						changed := true].
					tB == fB
						ifTrue: [
							term op: #br; operands: #(); aux: tB.
							changed := true]
						ifFalse: [
							cond isConstantInt
								ifTrue: [
									| target |
									target := cond constantValue ~= 0 ifTrue: [tB] ifFalse: [fB].
									term op: #br; operands: #(); aux: target.
									changed := true]
								ifFalse: [
									(cond op == #xor and: [(cond operands at: 2) resolve isConstantInt and: [(cond operands at: 2) resolve constantValue = 1 and: [(cond operands at: 1) resolve type == #bool]]]) ifTrue: [
										| oldHint invHint |
										oldHint := term aux at: 3.
										invHint := oldHint == #likely ifTrue: [#unlikely] ifFalse: [oldHint == #unlikely ifTrue: [#likely] ifFalse: [oldHint]].
										term operands at: 1 put: (cond operands at: 1) resolve.
										term aux: {fB. tB. invHint}.
										changed := true]]]].
				term op == #switch ifTrue: [
					| val |
					val := term operands first resolve.
					val isConstantInt ifTrue: [
						| v target |
						v := val constantValue.
						target := term aux at: 2.
						(term aux at: 1) do: [:assoc |
							assoc key = v ifTrue: [target := assoc value]].
						term op: #br; operands: #(); aux: target.
						changed := true]]]].
		"2. Remove unreachable blocks and simplify trivial phis."
		self removeUnreachableBlocks: fn.
		"3. Jump-thread cbr(phi) blocks where predecessor supplies a constant (folds short-circuit && / ||)."
		changed := (self threadBooleanPhis: fn) or: [changed].
		"4. Bypass empty unconditional-br trampoline blocks."
		changed := (self bypassEmptyBlocks: fn) or: [changed].
		"5. Merge linear blocks A -> B where A has sole succ B and B has sole pred A (and B is not entry, and no jumpTable points to B)."
		changed := (self mergeLinearBlocks: fn) or: [changed]].
	self resolveAllOperands: fn
!
threadBooleanPhis: fn
	"Redirect constant incoming edges of a block whose sole instruction is cbr(phi) directly to tB or fB."
	| jtTargets useCounts threaded |
	fn blocks size <= 2 ifTrue: [^false].
	jtTargets := IdentitySet new.
	fn jumpTables do: [:jt | jt targetBlocks do: [:tb | jtTargets add: tb]].
	useCounts := IdentityDictionary new.
	fn blocks do: [:b |
		b phis do: [:phi |
			phi operands do: [:o |
				| r |
				r := o resolve.
				useCounts at: r put: (useCounts at: r ifAbsent: [0]) + 1]].
		b instructions do: [:inst |
			inst operands do: [:o |
				| r |
				r := o resolve.
				useCounts at: r put: (useCounts at: r ifAbsent: [0]) + 1]]].
	threaded := false.
	fn blocks do: [:m |
		(m ~~ fn entryBlock and: [(jtTargets includes: m) not and: [m phis size = 1]]) ifTrue: [
			| term |
			term := m terminator.
			(term notNil and: [term op == #cbr]) ifTrue: [
				| p cond tB fB invert ok |
				p := m phis first.
				cond := term operands first resolve.
				tB := term aux at: 1.
				fB := term aux at: 2.
				invert := false.
				ok := false.
				(m instructions size = 1 and: [cond == p and: [(useCounts at: p ifAbsent: [0]) = 1]])
					ifTrue: [ok := true]
					ifFalse: [
						(cond op == #icmp and: [cond block == m and: [(useCounts at: cond ifAbsent: [0]) = 1 and: [
							(cond operands at: 1) resolve == p and: [(useCounts at: p ifAbsent: [0]) = 1 and: [
								(cond operands at: 2) resolve isConstantInt and: [(cond operands at: 2) resolve constantValue = 0 and: [
									cond aux == #ne or: [cond aux == #eq]]]]]]]]) ifTrue: [
							(m instructions allSatisfy: [:mi |
								mi == term or: [mi == cond or: [mi isConstantInt and: [(useCounts at: mi ifAbsent: [0]) <= 1]]]]) ifTrue: [
								invert := cond aux == #eq.
								ok := true]]].
				(ok and: [tB ~~ m and: [fB ~~ m]]) ifTrue: [
					1 to: p aux size do: [:pi |
						| pred val |
						pred := p aux at: pi.
						val := (p operands at: pi) resolve.
						val isConstantInt ifTrue: [
							| isTrue target predTerm canThread |
							isTrue := val constantValue ~= 0.
							invert ifTrue: [isTrue := isTrue not].
							target := isTrue ifTrue: [tB] ifFalse: [fB].
							predTerm := pred terminator.
							canThread := pred ~~ m and: [predTerm notNil and: [(predTerm op == #br or: [predTerm op == #cbr]) and: [
								target phis isEmpty or: [
									(target predecessors identityIncludes: pred) not and: [
										target phis allSatisfy: [:tp | tp aux identityIncludes: m]]]]]].
							canThread ifTrue: [
								| redirected |
								redirected := false.
								predTerm op == #br ifTrue: [
									predTerm aux == m ifTrue: [
										predTerm aux: target.
										redirected := true]].
								predTerm op == #cbr ifTrue: [
									(predTerm aux at: 1) == m ifTrue: [
										predTerm aux at: 1 put: target.
										redirected := true].
									(predTerm aux at: 2) == m ifTrue: [
										predTerm aux at: 2 put: target.
										redirected := true]].
								redirected ifTrue: [
									target phis notEmpty ifTrue: [
										target phis do: [:tp |
											| mVal newOps newAux |
											mVal := nil.
											1 to: tp aux size do: [:ki |
												(tp aux at: ki) == m ifTrue: [mVal := (tp operands at: ki) resolve]].
											newOps := tp operands copyWith: mVal.
											newAux := tp aux copyWith: pred.
											tp operands: newOps.
											tp aux: newAux].
										target predecessors add: pred].
									threaded := true]]]]]]]].
	threaded ifTrue: [self removeUnreachableBlocks: fn].
	^threaded
!
bypassEmptyBlocks: fn
	"Bypass empty blocks containing only an unconditional br target."
	| jtTargets emptyMap bypassed |
	fn blocks size <= 2 ifTrue: [^false].
	jtTargets := IdentitySet new.
	fn jumpTables do: [:jt | jt targetBlocks do: [:tb | jtTargets add: tb]].
	emptyMap := IdentityDictionary new.
	fn blocks do: [:b |
		(b ~~ fn entryBlock and: [(jtTargets includes: b) not and: [
			b phis isEmpty and: [b instructions size = 1 and: [b instructions first op == #br]]]]) ifTrue: [
			| t |
			t := b instructions first aux.
			t ~~ b ifTrue: [emptyMap at: b put: t]]].
	emptyMap isEmpty ifTrue: [^false].
	bypassed := false.
	fn blocks do: [:p |
		| pTerm |
		pTerm := p terminator.
		(pTerm notNil and: [pTerm op == #br or: [pTerm op == #cbr]]) ifTrue: [
			pTerm op == #br
				ifTrue: [
					| e target |
					e := pTerm aux.
					target := emptyMap at: e ifAbsent: [nil].
					(target notNil and: [target ~~ p and: [
						target phis isEmpty or: [
							(target predecessors identityIncludes: p) not and: [
								target phis allSatisfy: [:tp | tp aux identityIncludes: e]]]]]) ifTrue: [
						pTerm aux: target.
						target phis notEmpty ifTrue: [
							target phis do: [:tp |
								| eVal |
								eVal := nil.
								1 to: tp aux size do: [:ki |
									(tp aux at: ki) == e ifTrue: [eVal := (tp operands at: ki) resolve]].
								tp operands: (tp operands copyWith: eVal).
								tp aux: (tp aux copyWith: p)].
							target predecessors add: p].
						bypassed := true]]
				ifFalse: [
					1 to: 2 do: [:slot |
						| e target |
						e := pTerm aux at: slot.
						target := emptyMap at: e ifAbsent: [nil].
						(target notNil and: [target ~~ p and: [
							target phis isEmpty or: [
								(target predecessors identityIncludes: p) not and: [
									target phis allSatisfy: [:tp | tp aux identityIncludes: e]]]]]) ifTrue: [
							pTerm aux at: slot put: target.
							target phis notEmpty ifTrue: [
								target phis do: [:tp |
									| eVal |
									eVal := nil.
									1 to: tp aux size do: [:ki |
										(tp aux at: ki) == e ifTrue: [eVal := (tp operands at: ki) resolve]].
									tp operands: (tp operands copyWith: eVal).
									tp aux: (tp aux copyWith: p)].
								target predecessors add: p].
							bypassed := true]]]]].
	bypassed ifTrue: [self removeUnreachableBlocks: fn].
	^bypassed
!
mergeLinearBlocks: fn
	| jtTargets merged |
	jtTargets := IdentitySet new.
	fn jumpTables do: [:jt | jt targetBlocks do: [:tb | jtTargets add: tb]].
	merged := false.
	fn blocks do: [:a |
		| term |
		term := a terminator.
		(term notNil and: [term op == #br]) ifTrue: [
			| b |
			b := term aux.
			(b ~~ a and: [b ~~ fn entryBlock and: [(jtTargets includes: b) not and: [
				b predecessors size = 1 and: [b predecessors first == a and: [a successors size = 1]]]]]) ifTrue: [
				"Replace any phis in b (all have 1 pred = a)."
				b phis do: [:phi |
					| val |
					val := nil.
					1 to: phi aux size do: [:i |
						(phi aux at: i) == a ifTrue: [val := (phi operands at: i) resolve]].
					val isNil ifTrue: [phi operands notEmpty ifTrue: [val := phi operands first resolve]].
					val notNil ifTrue: [phi replaceWith: val]].
				b phis removeAll.
				"Remove A's br terminator and append B's instructions."
				a instructions removeLast.
				b instructions do: [:inst |
					inst block: a.
					a instructions add: inst].
				b instructions removeAll.
				"Update phis in B's successors to reference A instead of B."
				a terminatorTargets do: [:succ |
					succ phis do: [:phi |
						1 to: phi aux size do: [:i |
							(phi aux at: i) == b ifTrue: [phi aux at: i put: a]]]].
				merged := true]]].
	merged ifTrue: [self removeUnreachableBlocks: fn].
	^merged
! !

!LTCOptimizer methodsFor: 'dominators and loops'!
computeDominators: fn
	"Cooper-Harvey-Kennedy iterative dominator algorithm in O(B) using RPO-indexed arrays."
	| rpo n idoms changed entry |
	fn blocks isEmpty ifTrue: [^self].
	fn rebuildCFGEdges.
	fn blocks do: [:b | b clearDominators].
	rpo := self computeRPO: fn.
	n := rpo size.
	1 to: n do: [:i | (rpo at: i) rpoIndex: i].
	idoms := Array new: n.
	idoms at: 1 put: 1.
	changed := true.
	[changed] whileTrue: [
		changed := false.
		2 to: n do: [:i |
			| b newIdom |
			b := rpo at: i.
			newIdom := nil.
			b predecessors do: [:p |
				| pi |
				pi := p rpoIndex.
				(pi > 0 and: [(idoms at: pi) notNil]) ifTrue: [
					newIdom isNil
						ifTrue: [newIdom := pi]
						ifFalse: [newIdom := self intersect: pi and: newIdom idoms: idoms]]].
			(newIdom notNil and: [(idoms at: i) ~= newIdom]) ifTrue: [
				idoms at: i put: newIdom.
				changed := true]]].
	entry := rpo at: 1.
	entry idom: entry.
	2 to: n do: [:i |
		| b idIdx idB |
		b := rpo at: i.
		idIdx := idoms at: i.
		idIdx notNil ifTrue: [
			idB := rpo at: idIdx.
			b idom: idB.
			idB domChildren add: b]].
	fn blocks: rpo
!
intersect: b1 and: b2 idoms: idoms
	| f1 f2 |
	f1 := b1.
	f2 := b2.
	[f1 ~= f2] whileTrue: [
		[f1 > f2] whileTrue: [f1 := idoms at: f1].
		[f2 > f1] whileTrue: [f2 := idoms at: f2]].
	^f1
!
computeRPO: fn
	"Iterative DFS post-order reversed -> RPO (no recursion limit issues on 23k-block functions)."
	| visited stack idxStack postOrder n rpo |
	n := fn blocks size.
	visited := IdentitySet new: n * 2.
	postOrder := OrderedCollection new: n.
	stack := OrderedCollection new.
	idxStack := OrderedCollection new.
	visited add: fn entryBlock.
	stack add: fn entryBlock.
	idxStack add: 1.
	[stack isEmpty] whileFalse: [
		| b idx succs |
		b := stack last.
		idx := idxStack last.
		succs := b successors.
		idx <= succs size
			ifTrue: [
				| s |
				idxStack at: idxStack size put: idx + 1.
				s := succs at: idx.
				(visited includes: s) ifFalse: [
					visited add: s.
					stack add: s.
					idxStack add: 1]]
			ifFalse: [
				stack removeLast.
				idxStack removeLast.
				postOrder add: b]].
	rpo := OrderedCollection new: postOrder size.
	postOrder size to: 1 by: -1 do: [:i | rpo add: (postOrder at: i)].
	^rpo
!
computeLoopDepths: fn
	"Detect natural loops from backedges (tail -> header where header dominates tail) and increment loopDepth."
	| loopBodies |
	fn blocks do: [:b | b loopDepth: 0].
	"Backedge check is O(E)."
	loopBodies := IdentityDictionary new.
	fn blocks do: [:tail |
		tail successors do: [:hdr |
			(hdr rpoIndex <= tail rpoIndex and: [hdr dominates: tail]) ifTrue: [
				| body work |
				body := loopBodies at: hdr ifAbsentPut: [IdentitySet with: hdr].
				(body includes: tail) ifFalse: [
					body add: tail.
					work := OrderedCollection with: tail.
					[work isEmpty] whileFalse: [
						| cur |
						cur := work removeLast.
						cur predecessors do: [:p |
							(body includes: p) ifFalse: [
								body add: p.
								work add: p]]]]]]].
	loopBodies valuesDo: [:body |
		body do: [:b | b loopDepth: b loopDepth + 1]]
! !

!LTCOptimizer methodsFor: 'instruction simplification'!
simplifyInstructions: fn
	fn blocks do: [:b |
		b phis do: [:phi |
			| trivial |
			phi resolveOperands.
			trivial := self checkTrivialPhi: phi values: phi operands.
			trivial notNil ifTrue: [phi replaceWith: trivial]].
		b instructions do: [:inst |
			inst replacement isNil ifTrue: [
				inst resolveOperands.
				self simplifyInst: inst in: b]]]
!
simplifyInst: inst in: block
	| op |
	op := inst op.
	op == #copy ifTrue: [
		inst replaceWith: inst operands first resolve.
		^self].
	"Fold constant offsets into #load and #store."
	(op == #load or: [op == #store]) ifTrue: [
		self foldAddressOffset: inst.
		^self].
	"Unary constant folding / cast simplification."
	(#(#neg #not #zext #sext #trunc #bitcast) includes: op) ifTrue: [
		self simplifyUnary: inst in: block.
		^self].
	"Integer binary simplification & constant folding."
	(#(#add #sub #mul #sdiv #udiv #srem #urem #and #or #xor #shl #lshr #ashr) includes: op) ifTrue: [
		self simplifyIntBinary: inst in: block.
		^self].
	"Integer comparison simplification & constant folding."
	op == #icmp ifTrue: [
		self simplifyICmp: inst in: block.
		^self]
!
foldAddressOffset: inst
	| base curOff |
	base := inst operands first resolve.
	curOff := inst aux ifNil: [0].
	"Repeatedly peel add/sub with constant int off base address."
	[base op == #add or: [base op == #sub]] whileTrue: [
		| rhs delta newOff |
		rhs := (base operands at: 2) resolve.
		rhs isConstantInt ifFalse: [^self].
		delta := base op == #add ifTrue: [rhs constantValue] ifFalse: [rhs constantValue negated].
		newOff := curOff + delta.
		"Keep folded offset within signed 32-bit range."
		(newOff < -2147483648 or: [newOff > 2147483647]) ifTrue: [^self].
		base := (base operands at: 1) resolve.
		curOff := newOff.
		inst operands at: 1 put: base.
		inst aux: curOff]
!
simplifyUnary: inst in: block
	| op a t |
	op := inst op.
	a := inst operands first resolve.
	t := inst type.
	(op == #zext or: [op == #sext or: [op == #trunc or: [op == #bitcast]]]) ifTrue: [
		a type == t ifTrue: [
			inst replaceWith: a.
			^self]].
	"trunc(zext(x)) or trunc(sext(x)) back to original width"
	(op == #trunc and: [(a op == #zext or: [a op == #sext]) and: [
		(LTCType byteSize: a operands first resolve type) = (LTCType byteSize: t)]]) ifTrue: [
		a operands first resolve type == t ifTrue: [
			inst replaceWith: a operands first resolve.
			^self]].
	"Constant fold integer unary ops"
	a isConstantInt ifTrue: [
		| v |
		v := a constantValue.
		op == #neg ifTrue: [
			self turnIntoConstInt: inst value: (self maskValue: v negated type: t).
			^self].
		op == #not ifTrue: [
			self turnIntoConstInt: inst value: (self maskValue: v bitInvert type: t).
			^self].
		op == #zext ifTrue: [
			self turnIntoConstInt: inst value: (self zeroExtend: v from: a type).
			^self].
		op == #sext ifTrue: [
			self turnIntoConstInt: inst value: (self signExtend: v from: a type).
			^self].
		op == #trunc ifTrue: [
			self turnIntoConstInt: inst value: (self maskValue: v type: t).
			^self]]
!
simplifyIntBinary: inst in: block
	| op a b t |
	op := inst op.
	a := (inst operands at: 1) resolve.
	b := (inst operands at: 2) resolve.
	t := inst type.
	"Canonicalize commutative ops: constant on the right."
	((#(#add #mul #and #or #xor) includes: op) and: [a isConstantInt and: [b isConstantInt not]]) ifTrue: [
		inst operands at: 1 put: b.
		inst operands at: 2 put: a.
		a := inst operands at: 1.
		b := inst operands at: 2].
	"Both constants -> constant fold."
	(a isConstantInt and: [b isConstantInt]) ifTrue: [
		| folded |
		folded := self evalConstBinOp: op a: a constantValue b: b constantValue type: t.
		folded notNil ifTrue: [
			self turnIntoConstInt: inst value: folded.
			^self]].
	"Same operand identities."
	a == b ifTrue: [
		(op == #sub or: [op == #xor]) ifTrue: [
			self turnIntoConstInt: inst value: 0.
			^self].
		(op == #and or: [op == #or]) ifTrue: [
			inst replaceWith: a.
			^self]].
	"Right-hand constant algebraic simplifications & strength reduction."
	b isConstantInt ifTrue: [
		| c |
		c := b constantValue.
		(op == #add or: [op == #sub]) ifTrue: [
			c = 0 ifTrue: [inst replaceWith: a. ^self].
			"Reassociate add/sub(add/sub(x, c1), c2) -> add(x, combined)."
			(a op == #add or: [a op == #sub]) ifTrue: [
				| ar |
				ar := (a operands at: 2) resolve.
				ar isConstantInt ifTrue: [
					| c1 c2 combined cInst |
					c1 := a op == #add ifTrue: [ar constantValue] ifFalse: [ar constantValue negated].
					c2 := op == #add ifTrue: [c] ifFalse: [c negated].
					combined := self maskValue: c1 + c2 type: t.
					combined = 0 ifTrue: [inst replaceWith: (a operands at: 1) resolve. ^self].
					cInst := block function newInst: #constInt type: (t == #ptr ifTrue: [#i64] ifFalse: [t]) operands: #() aux: combined.
					"Note: emit cInst into entry or reuse b's const if safe - we mutate inst to add(a.op1, cInst)."
					"To stay strictly valid in-place without mutating block's list during iteration, only update if combined fits in new const in entry."
					cInst block: block function entryBlock.
					block function entryBlock addInstBeforeTerminator: cInst.
					inst op: #add.
					inst operands at: 1 put: (a operands at: 1) resolve.
					inst operands at: 2 put: cInst.
					^self]]].
		op == #mul ifTrue: [
			c = 0 ifTrue: [self turnIntoConstInt: inst value: 0. ^self].
			c = 1 ifTrue: [inst replaceWith: a. ^self].
			(c > 1 and: [(c bitAnd: c - 1) = 0]) ifTrue: [
				| shift shInst |
				shift := c highBit - 1.
				shInst := block function newInst: #constInt type: t operands: #() aux: shift.
				block function entryBlock addInstBeforeTerminator: shInst.
				inst op: #shl.
				inst operands at: 2 put: shInst.
				^self]].
		op == #udiv ifTrue: [
			c = 1 ifTrue: [inst replaceWith: a. ^self].
			(c > 1 and: [(c bitAnd: c - 1) = 0]) ifTrue: [
				| shift shInst |
				shift := c highBit - 1.
				shInst := block function newInst: #constInt type: t operands: #() aux: shift.
				block function entryBlock addInstBeforeTerminator: shInst.
				inst op: #lshr.
				inst operands at: 2 put: shInst.
				^self]].
		op == #urem ifTrue: [
			c = 1 ifTrue: [self turnIntoConstInt: inst value: 0. ^self].
			(c > 1 and: [(c bitAnd: c - 1) = 0]) ifTrue: [
				| maskInst |
				maskInst := block function newInst: #constInt type: t operands: #() aux: c - 1.
				block function entryBlock addInstBeforeTerminator: maskInst.
				inst op: #and.
				inst operands at: 2 put: maskInst.
				^self]].
		op == #and ifTrue: [
			c = 0 ifTrue: [self turnIntoConstInt: inst value: 0. ^self].
			(c = -1 or: [c = ((1 bitShift: (LTCType bitWidth: t)) - 1)]) ifTrue: [inst replaceWith: a. ^self]].
		op == #or ifTrue: [
			c = 0 ifTrue: [inst replaceWith: a. ^self]].
		op == #xor ifTrue: [
			c = 0 ifTrue: [inst replaceWith: a. ^self].
			(c = 1 and: [t == #bool and: [a op == #icmp]]) ifTrue: [
				inst op: #icmp.
				inst operands: {a operands first resolve. (a operands at: 2) resolve}.
				inst aux: (self invertCond: a aux).
				^self]].
		(#(#shl #lshr #ashr) includes: op) ifTrue: [
			c = 0 ifTrue: [inst replaceWith: a. ^self]]]
!
simplifyICmp: inst in: block
	| a b cond |
	a := (inst operands at: 1) resolve.
	b := (inst operands at: 2) resolve.
	cond := inst aux.
	"Canonicalize constant to the right."
	(a isConstantInt and: [b isConstantInt not]) ifTrue: [
		inst operands at: 1 put: b.
		inst operands at: 2 put: a.
		inst aux: (self swapCond: cond).
		a := inst operands at: 1.
		b := inst operands at: 2.
		cond := inst aux].
	"Constant fold."
	(a isConstantInt and: [b isConstantInt]) ifTrue: [
		| res |
		res := self evalICmp: cond a: a constantValue b: b constantValue type: a type.
		self turnIntoConstInt: inst value: (res ifTrue: [1] ifFalse: [0]).
		^self].
	"Same operand."
	a == b ifTrue: [
		(#(#eq #sle #sge #ule #uge) includes: cond)
			ifTrue: [self turnIntoConstInt: inst value: 1]
			ifFalse: [self turnIntoConstInt: inst value: 0].
		^self].
	"Boolean condition simplification: icmp(ne, boolVal, 0) -> boolVal; icmp(eq, icmp(c, x, y), 0) -> icmp(inv(c), x, y)."
	(b isConstantInt and: [b constantValue = 0]) ifTrue: [
		"Peel zext of bool"
		(a op == #zext and: [a operands first resolve type == #bool]) ifTrue: [
			a := a operands first resolve.
			inst operands at: 1 put: a].
		a type == #bool ifTrue: [
			cond == #ne ifTrue: [inst replaceWith: a. ^self].
			(cond == #eq and: [a op == #icmp]) ifTrue: [
				inst operands: {a operands first resolve. (a operands at: 2) resolve}.
				inst aux: (self invertCond: a aux).
				^self]]]
!
turnIntoConstInt: inst value: anInteger
	inst op: #constInt; operands: #(); aux: anInteger
!
maskValue: val type: t
	| bits mask |
	bits := LTCType bitWidth: t.
	bits = 0 ifTrue: [^val].
	mask := (1 bitShift: bits) - 1.
	(LTCType isSigned: t) ifTrue: [
		| u signBit |
		u := val bitAnd: mask.
		signBit := 1 bitShift: bits - 1.
		^u >= signBit ifTrue: [u - (1 bitShift: bits)] ifFalse: [u]].
	^val bitAnd: mask
!
zeroExtend: val from: t
	| bits |
	bits := LTCType bitWidth: t.
	bits = 0 ifTrue: [^val].
	^val bitAnd: ((1 bitShift: bits) - 1)
!
signExtend: val from: t
	| bits u signBit |
	bits := LTCType bitWidth: t.
	bits = 0 ifTrue: [^val].
	u := val bitAnd: ((1 bitShift: bits) - 1).
	signBit := 1 bitShift: bits - 1.
	^u >= signBit ifTrue: [u - (1 bitShift: bits)] ifFalse: [u]
!
evalConstBinOp: op a: va b: vb type: t
	| ua ub sa sb bits mask |
	bits := LTCType bitWidth: t.
	mask := (1 bitShift: bits) - 1.
	ua := va bitAnd: mask.
	ub := vb bitAnd: mask.
	sa := self signExtend: va from: t.
	sb := self signExtend: vb from: t.
	op == #add ifTrue: [^self maskValue: ua + ub type: t].
	op == #sub ifTrue: [^self maskValue: ua - ub type: t].
	op == #mul ifTrue: [^self maskValue: ua * ub type: t].
	op == #and ifTrue: [^self maskValue: (ua bitAnd: ub) type: t].
	op == #or ifTrue: [^self maskValue: (ua bitOr: ub) type: t].
	op == #xor ifTrue: [^self maskValue: (ua bitXor: ub) type: t].
	op == #shl ifTrue: [^self maskValue: (ua bitShift: (ub bitAnd: bits - 1)) type: t].
	op == #lshr ifTrue: [^self maskValue: (ua bitShift: (ub bitAnd: bits - 1) negated) type: t].
	op == #ashr ifTrue: [^self maskValue: (sa bitShift: (ub bitAnd: bits - 1) negated) type: t].
	op == #udiv ifTrue: [ub = 0 ifTrue: [^nil]. ^self maskValue: ua // ub type: t].
	op == #urem ifTrue: [ub = 0 ifTrue: [^nil]. ^self maskValue: ua \\ ub type: t].
	op == #sdiv ifTrue: [sb = 0 ifTrue: [^nil]. ^self maskValue: (sa quo: sb) type: t].
	op == #srem ifTrue: [sb = 0 ifTrue: [^nil]. ^self maskValue: (sa rem: sb) type: t].
	^nil
!
evalICmp: cond a: va b: vb type: t
	| ua ub sa sb |
	ua := self zeroExtend: va from: t.
	ub := self zeroExtend: vb from: t.
	sa := self signExtend: va from: t.
	sb := self signExtend: vb from: t.
	cond == #eq ifTrue: [^ua = ub].
	cond == #ne ifTrue: [^ua ~= ub].
	cond == #slt ifTrue: [^sa < sb].
	cond == #sle ifTrue: [^sa <= sb].
	cond == #sgt ifTrue: [^sa > sb].
	cond == #sge ifTrue: [^sa >= sb].
	cond == #ult ifTrue: [^ua < ub].
	cond == #ule ifTrue: [^ua <= ub].
	cond == #ugt ifTrue: [^ua > ub].
	cond == #uge ifTrue: [^ua >= ub].
	^false
!
swapCond: cond
	cond == #slt ifTrue: [^#sgt].
	cond == #sle ifTrue: [^#sge].
	cond == #sgt ifTrue: [^#slt].
	cond == #sge ifTrue: [^#sle].
	cond == #ult ifTrue: [^#ugt].
	cond == #ule ifTrue: [^#uge].
	cond == #ugt ifTrue: [^#ult].
	cond == #uge ifTrue: [^#ule].
	^cond
!
invertCond: cond
	cond == #eq ifTrue: [^#ne].
	cond == #ne ifTrue: [^#eq].
	cond == #slt ifTrue: [^#sge].
	cond == #sle ifTrue: [^#sgt].
	cond == #sgt ifTrue: [^#sle].
	cond == #sge ifTrue: [^#slt].
	cond == #ult ifTrue: [^#uge].
	cond == #ule ifTrue: [^#ugt].
	cond == #ugt ifTrue: [^#ule].
	cond == #uge ifTrue: [^#ult].
	^cond
! !

!LTCOptimizer methodsFor: 'local forwarding and GVN'!
localForwarding: fn
	"Within each basic block:
	 1) Forward writePinned(reg, v) -> readPinned(reg) and CSE readPinned(reg).
	 2) Forward store(base, off, val) -> load(base, off) and CSE load(base, off) when no aliasing store/call intervenes."
	fn blocks do: [:b |
		| pinnedVals memVals lastPinnedWrite |
		pinnedVals := Dictionary new.
		lastPinnedWrite := Dictionary new.
		memVals := Dictionary new.
		b instructions do: [:inst |
			inst replacement isNil ifTrue: [
				| op |
				inst resolveOperands.
				op := inst op.
				op == #readPinned ifTrue: [
					| reg known |
					reg := inst aux.
					known := pinnedVals at: reg ifAbsent: [nil].
					(known notNil and: [known type == inst type])
						ifTrue: [inst replaceWith: known]
						ifFalse: [pinnedVals at: reg put: inst].
					lastPinnedWrite removeKey: reg ifAbsent: []].
				op == #writePinned ifTrue: [
					| reg val prevWrite |
					reg := inst aux.
					val := inst operands first resolve.
					prevWrite := lastPinnedWrite at: reg ifAbsent: [nil].
					"If writing the exact same SSA value already known in this pinned reg, eliminate redundant writePinned."
					(pinnedVals at: reg ifAbsent: [nil]) == val
						ifTrue: [inst op: #copy; operands: {val}; aux: nil; replaceWith: val]
						ifFalse: [
							"If previous writePinned to same reg had no intervening readPinned, kill the earlier dead write."
							prevWrite notNil ifTrue: [
								prevWrite op: #copy; operands: {prevWrite operands first resolve}; aux: nil; replaceWith: prevWrite operands first resolve].
							pinnedVals at: reg put: val.
							lastPinnedWrite at: reg put: inst]].
				op == #load ifTrue: [
					| base off key known |
					base := inst operands first resolve.
					off := inst aux ifNil: [0].
					key := {base id. off. inst type}.
					known := memVals at: key ifAbsent: [nil].
					known notNil
						ifTrue: [inst replaceWith: known]
						ifFalse: [memVals at: key put: inst]].
				op == #store ifTrue: [
					| base off val key |
					base := inst operands first resolve.
					off := inst aux ifNil: [0].
					val := (inst operands at: 2) resolve.
					"Invalidate potentially aliasing cached memory entries."
					self invalidateMemVals: memVals forStoreBase: base offset: off size: (LTCType byteSize: val type).
					key := {base id. off. val type}.
					memVals at: key put: val].
				(#(#call #callIndirect #memcpy #memsetZero #atomicLoad #atomicStore #atomicXchg #memBarrier) includes: op) ifTrue: [
					memVals removeAll]]]]
!
invalidateMemVals: memVals forStoreBase: base offset: off size: sz
	"Keep entries provably non-aliasing (same base with non-overlapping offset range), drop everything else."
	| toRemove |
	memVals isEmpty ifTrue: [^self].
	toRemove := OrderedCollection new.
	memVals keysAndValuesDo: [:key :val |
		| kBaseId kOff kSz |
		kBaseId := key at: 1.
		kOff := key at: 2.
		kSz := LTCType byteSize: (key at: 3).
		(kBaseId = base id)
			ifTrue: [
				"Same base pointer: only aliases if [off, off+sz) overlaps [kOff, kOff+kSz)."
				(off + sz > kOff and: [kOff + kSz > off]) ifTrue: [toRemove add: key]]
			ifFalse: [toRemove add: key]].
	toRemove do: [:k | memVals removeKey: k]
!
dominatorGVN: fn
	"Iterative dominator-tree Global Value Numbering over pure instructions."
	| table stack |
	fn blocks isEmpty ifTrue: [^self].
	"Use an explicit stack of {block. addedKeysOrNil} so we never overflow call stack on deep dom trees."
	table := Dictionary new.
	stack := OrderedCollection new.
	stack add: {fn entryBlock. nil}.
	[stack isEmpty] whileFalse: [
		| frame b added |
		frame := stack last.
		b := frame at: 1.
		added := frame at: 2.
		added isNil
			ifTrue: [
				"Pre-order visit: process block b and push its domChildren."
				added := OrderedCollection new.
				frame at: 2 put: added.
				b instructions do: [:inst |
					inst replacement isNil ifTrue: [
						inst resolveOperands.
						(self isGVNCandidate: inst) ifTrue: [
							| key existing |
							key := self gvnKeyFor: inst.
							existing := table at: key ifAbsent: [nil].
							existing notNil
								ifTrue: [inst replaceWith: existing]
								ifFalse: [
									table at: key put: inst.
									added add: key]]]].
				b domChildren do: [:child |
					stack add: {child. nil}]]
			ifFalse: [
				"Post-order exit: pop scope entries."
				added do: [:k | table removeKey: k ifAbsent: []].
				stack removeLast]]
!
isGVNCandidate: inst
	| op |
	op := inst op.
	"Skip trivial constants/addresses that we prefer to keep cheap, or actually GVNing them is great except constInt which may bloat live ranges if hoisted far; still GVN globalAddr/stringAddr/allocaAddr/pure ALU."
	^#(#globalAddr #stringAddr #allocaAddr #funcAddr #jumpTableAddr
	   #add #sub #mul #and #or #xor #shl #lshr #ashr #neg #not
	   #fadd #fsub #fmul #fdiv #fneg #fabs #fsqrt #ftrunc
	   #zext #sext #trunc #bitcast #sitofp #uitofp #fptosi #fptoui #fpext #fptrunc
	   #icmp #fcmp #ctz32 #ctz64 #bswap16) includes: op
!
gvnKeyFor: inst
	| op n |
	op := inst op.
	n := inst operands size.
	n = 0 ifTrue: [^{op. inst type. inst aux}].
	n = 1 ifTrue: [^{op. inst type. (inst operands at: 1) resolve id. inst aux}].
	n = 2 ifTrue: [^{op. inst type. (inst operands at: 1) resolve id. (inst operands at: 2) resolve id. inst aux}].
	^{op. inst type. (inst operands collect: [:o | o resolve id]). inst aux}
! !

!LTCOptimizer methodsFor: 'LICM'!
hoistLoopInvariants: fn
	"Hoist safe loop-invariant pure instructions out of natural loops into a single dedicated preheader."
	| loopBodies |
	fn blocks size > 8000 ifTrue: [^self].
	loopBodies := IdentityDictionary new.
	fn blocks do: [:tail |
		tail successors do: [:hdr |
			(hdr rpoIndex <= tail rpoIndex and: [hdr dominates: tail]) ifTrue: [
				| body work |
				body := loopBodies at: hdr ifAbsentPut: [IdentitySet with: hdr].
				(body includes: tail) ifFalse: [
					body add: tail.
					work := OrderedCollection with: tail.
					[work isEmpty] whileFalse: [
						| cur |
						cur := work removeLast.
						cur predecessors do: [:p |
							(body includes: p) ifFalse: [
								body add: p.
								work add: p]]]]]]].
	loopBodies keysAndValuesDo: [:hdr :body |
		| outsidePreds preheader changed |
		outsidePreds := hdr predecessors reject: [:p | body includes: p].
		(outsidePreds size = 1 and: [outsidePreds first successors size = 1]) ifTrue: [
			preheader := outsidePreds first.
			changed := true.
			[changed] whileTrue: [
				changed := false.
				body do: [:b |
					| kept |
					kept := OrderedCollection new: b instructions size.
					b instructions do: [:inst |
						(inst replacement isNil and: [(self isLICMSafe: inst loopSize: body size) and: [
							inst operands allSatisfy: [:o |
								| r ob |
								r := o resolve.
								r isConstantInt or: [
									ob := r block.
									ob isNil or: [(body includes: ob) not]]]]])
							ifTrue: [
								preheader addInstBeforeTerminator: inst.
								changed := true]
							ifFalse: [kept add: inst]].
					b instructions: kept]]]]
!
isLICMSafe: inst loopSize: bodySize
	"Only hoist non-trapping pure instructions; never hoist constants (materialized lazily) and only hoist addresses out of tight loops."
	| op |
	op := inst op.
	(#(#globalAddr #stringAddr #allocaAddr #funcAddr #jumpTableAddr) includes: op) ifTrue: [
		^bodySize <= 16].
	^#(#add #sub #mul #and #or #xor #shl #lshr #ashr #neg #not
	   #zext #sext #trunc #bitcast #sitofp #uitofp #fpext #fptrunc
	   #fadd #fsub #fmul #fneg #fabs #icmp #fcmp) includes: op
! !

!LTCOptimizer methodsFor: 'dead code elimination'!
deadCodeElimination: fn
	| live work |
	live := IdentitySet new.
	work := OrderedCollection new.
	fn blocks do: [:b |
		b instructions do: [:inst |
			(inst replacement isNil and: [inst hasSideEffects]) ifTrue: [
				live add: inst.
				work add: inst]]].
	[work isEmpty] whileFalse: [
		| inst |
		inst := work removeLast.
		inst resolveOperands.
		inst operands do: [:o |
			| r |
			r := o resolve.
			(r notNil and: [(live includes: r) not]) ifTrue: [
				live add: r.
				work add: r]]].
	fn blocks do: [:b |
		| keptPhis keptInsts |
		b phis notEmpty ifTrue: [
			keptPhis := b phis select: [:p | p replacement isNil and: [live includes: p]].
			b phis removeAll; addAll: keptPhis].
		keptInsts := b instructions select: [:inst |
			inst replacement isNil and: [inst op == #param or: [live includes: inst]]].
		b instructions: keptInsts]
! !

!LTCOptimizer methodsFor: 'block layout'!
blockHasCall: aBlock
	aBlock instructions do: [:inst |
		(inst op == #call or: [inst op == #callIndirect]) ifTrue: [^true]].
	^false
!
orderBlocksHotCold: fn
	"Order blocks so hot paths and fallthroughs are contiguous, and cold/unreachable/noreturn blocks sit at the end."
	| coldBlocks hotOrder visited stack |
	fn blocks size <= 2 ifTrue: [^self].
	"Mark blocks containing noreturn calls or ending in unreachable as cold."
	fn blocks do: [:b |
		| term |
		term := b terminator.
		(term notNil and: [term op == #unreachable]) ifTrue: [b isCold: true].
		b instructions do: [:inst |
			((inst op == #call and: [(inst aux at: 6) == true]) or: [
				inst op == #callIndirect and: [(inst aux at: 2) == true]]) ifTrue: [
				b isCold: true]]].
	"Iterative DFS prioritizing hot fallthroughs: push cold/unlikely successors first so hot successors pop first."
	visited := IdentitySet new: fn blocks size * 2.
	hotOrder := OrderedCollection new: fn blocks size.
	coldBlocks := OrderedCollection new.
	stack := OrderedCollection with: fn entryBlock.
	[stack isEmpty] whileFalse: [
		| b term |
		b := stack removeLast.
		(visited includes: b) ifFalse: [
			visited add: b.
			(b isCold and: [b ~~ fn entryBlock])
				ifTrue: [coldBlocks add: b]
				ifFalse: [hotOrder add: b].
			term := b terminator.
			term notNil ifTrue: [
				term op == #cbr
					ifTrue: [
						| tB fB hint preferTrue |
						tB := term aux at: 1.
						fB := term aux at: 2.
						hint := term aux at: 3.
						"We want the LIKELY successor to be placed IMMEDIATELY after b (so push unlikely first, likely second)."
						hint == #likely
							ifTrue: [preferTrue := true]
							ifFalse: [
								hint == #unlikely
									ifTrue: [preferTrue := false]
									ifFalse: [
										tB loopDepth ~= fB loopDepth
											ifTrue: [preferTrue := tB loopDepth > fB loopDepth]
											ifFalse: [
												tB isCold ~= fB isCold
													ifTrue: [preferTrue := fB isCold]
													ifFalse: [
														preferTrue := (self blockHasCall: fB) and: [(self blockHasCall: tB) not]]]]].
						preferTrue
							ifTrue: [
								(visited includes: fB) ifFalse: [stack add: fB].
								(visited includes: tB) ifFalse: [stack add: tB]]
							ifFalse: [
								(visited includes: tB) ifFalse: [stack add: tB].
								(visited includes: fB) ifFalse: [stack add: fB]]]
					ifFalse: [
						| targets |
						targets := b terminatorTargets.
						targets size to: 1 by: -1 do: [:i |
							| t |
							t := targets at: i.
							(visited includes: t) ifFalse: [stack add: t]]]]]].
	hotOrder addAll: coldBlocks.
	fn blocks: hotOrder
! !
