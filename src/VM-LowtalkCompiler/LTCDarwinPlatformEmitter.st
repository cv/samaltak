Object subclass: #LTCDarwinPlatformEmitter
	instanceVariableNames: 'module fn blk globals'
	classVariableNames: ''
	package: 'VM-LowtalkCompiler'!

LTCDarwinPlatformEmitter comment: 'I emit the Darwin AppKit, CoreGraphics, SDL3, and coroutine stack-switch helpers from DarwinPlatformHost directly into LTCIR and ARM64 machine code, requiring no C compiler.'!

!LTCDarwinPlatformEmitter class methodsFor: 'emitting'!
emitIntoModule: anLTCModule
	^self new emitIntoModule: anLTCModule
!
encodedHelpers
	"Return raw ARM64 LTCEncodedFunctions for coroutine stack switch and HFA (CGRect/CGPoint/CGSize) objc_msgSend trampolines."
	^{
		self emitSamaltakSwitch.
		self emitObjcMsgSendRect.
		self emitObjcMsgSendPair.
		self emitObjcMsgSendConvertPoint
	}
!
emitSamaltakSwitch
	"Emit _samaltak_switch(x0=void** from, x1=void* to) matching DarwinPlatformHost cPreamble."
	| insts bytes |
	insts := #(
		16rD10283FF  "sub  sp, sp, #160"
		16rA90053F3  "stp  x19, x20, [sp, #0]"
		16rA9015BF5  "stp  x21, x22, [sp, #16]"
		16rA90263F7  "stp  x23, x24, [sp, #32]"
		16rA9036BF9  "stp  x25, x26, [sp, #48]"
		16rA90473FB  "stp  x27, x28, [sp, #64]"
		16rA9057BFD  "stp  x29, x30, [sp, #80]"
		16r6D0627E8  "stp  d8, d9, [sp, #96]"
		16r6D072FEA  "stp  d10, d11, [sp, #112]"
		16r6D0837EC  "stp  d12, d13, [sp, #128]"
		16r6D093FEE  "stp  d14, d15, [sp, #144]"
		16r910003E9  "mov  x9, sp"
		16rF9000009  "str  x9, [x0]"
		16r9100003F  "mov  sp, x1"
		16rA94053F3  "ldp  x19, x20, [sp, #0]"
		16rA9415BF5  "ldp  x21, x22, [sp, #16]"
		16rA94263F7  "ldp  x23, x24, [sp, #32]"
		16rA9436BF9  "ldp  x25, x26, [sp, #48]"
		16rA94473FB  "ldp  x27, x28, [sp, #64]"
		16rA9457BFD  "ldp  x29, x30, [sp, #80]"
		16r6D4627E8  "ldp  d8, d9, [sp, #96]"
		16r6D472FEA  "ldp  d10, d11, [sp, #112]"
		16r6D4837EC  "ldp  d12, d13, [sp, #128]"
		16r6D493FEE  "ldp  d14, d15, [sp, #144]"
		16r910283FF  "add  sp, sp, #160"
		16rD65F03C0  "ret"
	).
	bytes := ByteArray new: insts size * 4.
	insts doWithIndex: [:w :i | bytes uint32At: (i - 1) * 4 + 1 put: w].
	^LTCEncodedFunction
		name: '_samaltak_switch'
		isStatic: true
		isExport: false
		code: bytes
		relocations: #()
		jumpTables: #()
!
emitObjcMsgSendRect
	"Emit _samaltak_objc_rect(x0=id, x1=SEL, x2=double* out4): call objc_msgSend returning CGRect (d0..d3) and store into out4."
	| insts bytes relocs |
	insts := #(
		16rA9BE53F3  "stp  x19, x20, [sp, #-32] pre"
		16rA9017BFD  "stp  x29, x30, [sp, #16]"
		16rAA0203F3  "mov  x19, x2"
		16r94000000  "bl   _objc_msgSend"
		16r6D000660  "stp  d0, d1, [x19, #0]"
		16r6D010E62  "stp  d2, d3, [x19, #16]"
		16rA9417BFD  "ldp  x29, x30, [sp, #16]"
		16rA8C253F3  "ldp  x19, x20, [sp], #32"
		16rD65F03C0  "ret"
	).
	bytes := ByteArray new: insts size * 4.
	insts doWithIndex: [:w :i | bytes uint32At: (i - 1) * 4 + 1 put: w].
	relocs := {{12. '_objc_msgSend'. #branch26}}.
	^LTCEncodedFunction
		name: '_samaltak_objc_rect'
		isStatic: true
		isExport: false
		code: bytes
		relocations: relocs
		jumpTables: #()
!
emitObjcMsgSendPair
	"Emit _samaltak_objc_pair(x0=id, x1=SEL, x2=double* out2): call objc_msgSend returning CGPoint/CGSize (d0, d1) and store into out2."
	| insts bytes relocs |
	insts := #(
		16rA9BE53F3  "stp  x19, x20, [sp, #-32] pre"
		16rA9017BFD  "stp  x29, x30, [sp, #16]"
		16rAA0203F3  "mov  x19, x2"
		16r94000000  "bl   _objc_msgSend"
		16r6D000660  "stp  d0, d1, [x19, #0]"
		16rA9417BFD  "ldp  x29, x30, [sp, #16]"
		16rA8C253F3  "ldp  x19, x20, [sp], #32"
		16rD65F03C0  "ret"
	).
	bytes := ByteArray new: insts size * 4.
	insts doWithIndex: [:w :i | bytes uint32At: (i - 1) * 4 + 1 put: w].
	relocs := {{12. '_objc_msgSend'. #branch26}}.
	^LTCEncodedFunction
		name: '_samaltak_objc_pair'
		isStatic: true
		isExport: false
		code: bytes
		relocations: relocs
		jumpTables: #()
!
emitObjcMsgSendConvertPoint
	"Emit _samaltak_objc_convert_pt(x0=id, x1=SEL, x2=fromView, x3=double* out2, d0=px, d1=py): call objc_msgSend(x0,x1,x2,d0,d1) returning CGPoint (d0,d1) into out2."
	| insts bytes relocs |
	insts := #(
		16rA9BE53F3  "stp  x19, x20, [sp, #-32] pre"
		16rA9017BFD  "stp  x29, x30, [sp, #16]"
		16rAA0303F3  "mov  x19, x3"
		16r94000000  "bl   _objc_msgSend"
		16r6D000660  "stp  d0, d1, [x19, #0]"
		16rA9417BFD  "ldp  x29, x30, [sp, #16]"
		16rA8C253F3  "ldp  x19, x20, [sp], #32"
		16rD65F03C0  "ret"
	).
	bytes := ByteArray new: insts size * 4.
	insts doWithIndex: [:w :i | bytes uint32At: (i - 1) * 4 + 1 put: w].
	relocs := {{12. '_objc_msgSend'. #branch26}}.
	^LTCEncodedFunction
		name: '_samaltak_objc_convert_pt'
		isStatic: true
		isExport: false
		code: bytes
		relocations: relocs
		jumpTables: #()
! !

!LTCDarwinPlatformEmitter methodsFor: 'ir helpers'!
addGlobal: name size: bytes
	| g |
	g := LTCGlobal name: name size: bytes alignment: (bytes min: 8) static: true.
	module addGlobal: g.
	globals at: name put: g.
	^g
!
beginFunction: name returnType: retT paramTypes: pTypes isStatic: staticBool
	fn := LTCFunction module: module name: name returnType: retT paramTypes: pTypes.
	fn isStatic: staticBool.
	module addFunction: fn.
	blk := fn newBlock: 'entry'.
	pTypes doWithIndex: [:pt :i |
		| p |
		p := fn newInst: #param type: pt operands: #() aux: i.
		blk addInst: p.
		fn params add: p].
	^fn
!
param: idx
	^fn params at: idx
!
emit: op type: t operands: ops aux: aux
	^blk addInst: (fn newInst: op type: t operands: ops aux: aux)
!
constInt: val type: t
	^self emit: #constInt type: t operands: #() aux: val
!
constFloat: val
	^self emit: #constFloat type: #f64 operands: #() aux: val asFloat
!
str: aString
	^self emit: #stringAddr type: #ptr operands: #() aux: (module internString: aString)
!
globalAddr: name
	^self emit: #globalAddr type: #ptr operands: #() aux: (globals at: name)
!
funcAddr: name
	^self emit: #funcAddr type: #ptr operands: #() aux: name
!
loadGlobal: name type: t offset: off
	^self emit: #load type: t operands: {self globalAddr: name} aux: off
!
loadGlobal: name type: t
	^self loadGlobal: name type: t offset: 0
!
storeGlobal: name val: v offset: off
	^self emit: #store type: #void operands: {self globalAddr: name. v} aux: off
!
storeGlobal: name val: v
	^self storeGlobal: name val: v offset: 0
!
load: base type: t offset: off
	^self emit: #load type: t operands: {base} aux: off
!
store: base val: v offset: off
	^self emit: #store type: #void operands: {base. v} aux: off
!
call: name ret: retT args: argVals types: argTypes
	| isExt |
	isExt := (module isDefinedFunction: name) not.
	isExt ifTrue: [module noteExtern: name].
	^self emit: #call type: retT operands: argVals aux: {name. false. argVals size. argTypes. isExt. false}
!
callInd: fnPtr ret: retT args: argVals types: argTypes
	| ops |
	ops := Array new: argVals size + 1.
	ops at: 1 put: fnPtr.
	1 to: argVals size do: [:i | ops at: i + 1 put: (argVals at: i)].
	^self emit: #callIndirect type: retT operands: ops aux: {argTypes. false}
!
sel: nameString
	^self call: 'sel_registerName' ret: #ptr args: {self str: nameString} types: #(#ptr)
!
objcClass: nameString
	^self call: 'objc_getClass' ret: #ptr args: {self str: nameString} types: #(#ptr)
!
msgPtr: recv sel: selName
	^self call: 'objc_msgSend' ret: #ptr args: {recv. self sel: selName} types: #(#ptr #ptr)
!
msgPtr: recv sel: selName argPtr: a
	^self call: 'objc_msgSend' ret: #ptr args: {recv. self sel: selName. a} types: #(#ptr #ptr #ptr)
!
msgPtr: recv sel: selName argU64: a
	^self call: 'objc_msgSend' ret: #ptr args: {recv. self sel: selName. a} types: #(#ptr #ptr #u64)
!
msgU64: recv sel: selName
	^self call: 'objc_msgSend' ret: #u64 args: {recv. self sel: selName} types: #(#ptr #ptr)
!
msgI64: recv sel: selName
	^self call: 'objc_msgSend' ret: #i64 args: {recv. self sel: selName} types: #(#ptr #ptr)
!
msgU8: recv sel: selName
	^self call: 'objc_msgSend' ret: #u8 args: {recv. self sel: selName} types: #(#ptr #ptr)
!
msgU8: recv sel: selName argPtr: a
	^self call: 'objc_msgSend' ret: #u8 args: {recv. self sel: selName. a} types: #(#ptr #ptr #ptr)
!
msgF64: recv sel: selName
	^self call: 'objc_msgSend' ret: #f64 args: {recv. self sel: selName} types: #(#ptr #ptr)
!
msgVoid: recv sel: selName
	^self call: 'objc_msgSend' ret: #void args: {recv. self sel: selName} types: #(#ptr #ptr)
!
msgVoid: recv sel: selName argPtr: a
	^self call: 'objc_msgSend' ret: #void args: {recv. self sel: selName. a} types: #(#ptr #ptr #ptr)
!
msgVoid: recv sel: selName argU8: a
	^self call: 'objc_msgSend' ret: #void args: {recv. self sel: selName. a} types: #(#ptr #ptr #u8)
!
msgVoid: recv sel: selName argI64: a
	^self call: 'objc_msgSend' ret: #void args: {recv. self sel: selName. a} types: #(#ptr #ptr #i64)
!
msgVoid: recv sel: selName argU64: a
	^self call: 'objc_msgSend' ret: #void args: {recv. self sel: selName. a} types: #(#ptr #ptr #u64)
!
msgVoid: recv sel: selName argF64: a
	^self call: 'objc_msgSend' ret: #void args: {recv. self sel: selName. a} types: #(#ptr #ptr #f64)
!
br: targetBlock
	blk isTerminated ifFalse: [self emit: #br type: #void operands: #() aux: targetBlock]
!
cbr: cond true: tB false: fB
	blk isTerminated ifFalse: [self emit: #cbr type: #void operands: {cond} aux: {tB. fB. nil}]
!
retVoid
	blk isTerminated ifFalse: [self emit: #ret type: #void operands: #() aux: nil]
!
ret: val
	blk isTerminated ifFalse: [self emit: #ret type: #void operands: {val} aux: nil]
!
icmp: cc a: a b: b
	^self emit: #icmp type: #bool operands: {a. b} aux: cc
!
fcmp: cc a: a b: b
	^self emit: #fcmp type: #bool operands: {a. b} aux: cc
!
isNull: ptrVal
	^self icmp: #eq a: ptrVal b: (self constInt: 0 type: #ptr)
!
isNotNull: ptrVal
	^self icmp: #ne a: ptrVal b: (self constInt: 0 type: #ptr)
!
isZero: intVal
	^self icmp: #eq a: intVal b: (self constInt: 0 type: intVal type)
!
isNonZero: intVal
	^self icmp: #ne a: intVal b: (self constInt: 0 type: intVal type)
!
alloca: name size: bytes
	| al |
	al := fn newAlloca: name size: bytes alignment: 8.
	^self emit: #allocaAddr type: #ptr operands: #() aux: al
! !

!LTCDarwinPlatformEmitter methodsFor: 'emitting'!
emitIntoModule: anLTCModule
	module := anLTCModule.
	globals := Dictionary new.
	self declareGlobals.
	self emitCoreHelpers.
	self emitDesktopHelpers.
	self emitResizeHelpersA.
	self emitResizeHelpersB.
	self emitResizeHelpersC.
	self emitResizeHelpersD.
	self emitCoroutineHelpers.
	self emitPublicEntryPointsA.
	self emitPublicEntryPointsB.
	self emitPublicEntryPointsC.
	"Note externs needed by our raw ARM64 helpers."
	module noteExtern: 'objc_msgSend'.
	^module
!
declareGlobals
	self addGlobal: 'samaltak_application_send_event' size: 8.
	self addGlobal: 'samaltak_wheel_scale' size: 8.
	self addGlobal: 'samaltak_resizing' size: 8.
	self addGlobal: 'samaltak_resizing_sdl' size: 8.
	self addGlobal: 'samaltak_resize_edges' size: 4.
	self addGlobal: 'samaltak_resize_frame' size: 32.
	self addGlobal: 'samaltak_resize_decoration' size: 16.
	self addGlobal: 'samaltak_resize_mouse' size: 16.
	self addGlobal: 'samaltak_resize_requested' size: 16.
	self addGlobal: 'samaltak_resize_sent' size: 16.
	self addGlobal: 'samaltak_resize_released' size: 1.
	self addGlobal: 'samaltak_resize_released_at' size: 8.
	self addGlobal: 'samaltak_vm_sp' size: 8.
	self addGlobal: 'samaltak_entry' size: 8.
	self addGlobal: 'samaltak_main_sp' size: 8.
	self addGlobal: 'samaltak_on_vm' size: 1.
	self addGlobal: 'samaltak_vm_done' size: 1.
	self addGlobal: 'samaltak_request_ms' size: 4.
	self addGlobal: 'samaltak_frame_sw' size: 8.
	self addGlobal: 'samaltak_shown_sw' size: 8.
	self addGlobal: 'samaltak_frame_w' size: 4.
	self addGlobal: 'samaltak_frame_h' size: 4.
	self addGlobal: 'samaltak_shown_w' size: 4.
	self addGlobal: 'samaltak_shown_h' size: 4.
	self addGlobal: 'samaltak_listener_did_resize' size: 8.
	self addGlobal: 'samaltak_paste_installed' size: 1.
	self addGlobal: 'samaltak_hover_shown' size: 1.
	self addGlobal: 'samaltak_pass_through_cls' size: 8.
	self addGlobal: 'samaltak_corner_radius_inited' size: 1.
	self addGlobal: 'samaltak_corner_radius_val' size: 8
!
emitCoreHelpers
	"samaltak_ns_window(SDL_Window *sw) -> id"
	self beginFunction: 'samaltak_ns_window' returnType: #ptr paramTypes: #(#ptr) isStatic: true.
	[
		| props nsWin |
		props := self call: 'SDL_GetWindowProperties' ret: #u32 args: {self param: 1} types: #(#ptr).
		nsWin := self call: 'SDL_GetPointerProperty' ret: #ptr args: {props. self str: 'SDL.window.cocoa.window'. self constInt: 0 type: #ptr} types: #(#u32 #ptr #ptr).
		self ret: nsWin
	] value.

	"samaltak_string(const char *s) -> id"
	self beginFunction: 'samaltak_string' returnType: #ptr paramTypes: #(#ptr) isStatic: true.
	[
		| cls s |
		cls := self objcClass: 'NSString'.
		s := self msgPtr: cls sel: 'stringWithUTF8String:' argPtr: (self param: 1).
		self ret: s
	] value.

	"samaltak_desktop_level() -> i64"
	self beginFunction: 'samaltak_desktop_level' returnType: #i64 paramTypes: #() isStatic: true.
	[
		| lvl lvl64 res |
		lvl := self call: 'CGWindowLevelForKey' ret: #i32 args: {self constInt: 18 type: #i32} types: #(#i32).
		lvl64 := self emit: #sext type: #i64 operands: {lvl} aux: nil.
		res := self emit: #add type: #i64 operands: {lvl64. self constInt: 1 type: #i64} aux: nil.
		self ret: res
	] value.

	"samaltak_sdl_window(id window) -> SDL_Window*"
	self beginFunction: 'samaltak_sdl_window' returnType: #ptr paramTypes: #(#ptr) isStatic: true.
	[
		| nAlloca foundAlloca iAlloca all loopHdr loopCond loopBody matchB nextB doneB nVal iVal i64 off elemPtr sw nsWin |
		nAlloca := self alloca: 'n' size: 4.
		foundAlloca := self alloca: 'found' size: 8.
		iAlloca := self alloca: 'i' size: 4.
		self store: nAlloca val: (self constInt: 0 type: #i32) offset: 0.
		self store: foundAlloca val: (self constInt: 0 type: #ptr) offset: 0.
		self store: iAlloca val: (self constInt: 0 type: #i32) offset: 0.
		all := self call: 'SDL_GetWindows' ret: #ptr args: {nAlloca} types: #(#ptr).
		loopHdr := fn newBlock: 'sdlw_hdr'.
		loopCond := fn newBlock: 'sdlw_cond'.
		loopBody := fn newBlock: 'sdlw_body'.
		matchB := fn newBlock: 'sdlw_match'.
		nextB := fn newBlock: 'sdlw_next'.
		doneB := fn newBlock: 'sdlw_done'.
		self cbr: (self isNotNull: all) true: loopHdr false: doneB.
		blk := loopHdr.
		nVal := self load: nAlloca type: #i32 offset: 0.
		self br: loopCond.
		blk := loopCond.
		iVal := self load: iAlloca type: #i32 offset: 0.
		self cbr: (self icmp: #slt a: iVal b: nVal) true: loopBody false: doneB.
		blk := loopBody.
		i64 := self emit: #sext type: #i64 operands: {iVal} aux: nil.
		off := self emit: #shl type: #i64 operands: {i64. self constInt: 3 type: #i64} aux: nil.
		elemPtr := self emit: #add type: #ptr operands: {all. off} aux: nil.
		sw := self load: elemPtr type: #ptr offset: 0.
		nsWin := self call: 'samaltak_ns_window' ret: #ptr args: {sw} types: #(#ptr).
		self cbr: (self icmp: #eq a: nsWin b: (self param: 1)) true: matchB false: nextB.
		blk := matchB.
		self store: foundAlloca val: sw offset: 0.
		self br: nextB.
		blk := nextB.
		self store: iAlloca val: (self emit: #add type: #i32 operands: {iVal. self constInt: 1 type: #i32} aux: nil) offset: 0.
		self br: loopCond.
		blk := doneB.
		self call: 'SDL_free' ret: #void args: {all} types: #(#ptr).
		self ret: (self load: foundAlloca type: #ptr offset: 0)
	] value
!
emitDesktopHelpers
	"samaltak_system_corner_radius() -> f64"
	self beginFunction: 'samaltak_system_corner_radius' returnType: #f64 paramTypes: #() isStatic: true.
	[
		| inited initB doneB sel win cls initSel respB useDefaultB relCheckB relB rad |
		inited := self loadGlobal: 'samaltak_corner_radius_inited' type: #u8.
		initB := fn newBlock: 'cr_init'.
		doneB := fn newBlock: 'cr_done'.
		self cbr: (self isNonZero: inited) true: doneB false: initB.
		blk := initB.
		self storeGlobal: 'samaltak_corner_radius_inited' val: (self constInt: 1 type: #u8).
		self storeGlobal: 'samaltak_corner_radius_val' val: (self constFloat: 10.0).
		sel := self sel: '_cornerRadius'.
		cls := self objcClass: 'NSWindow'.
		win := self msgPtr: cls sel: 'alloc'.
		initSel := self sel: 'initWithContentRect:styleMask:backing:defer:'.
		win := self call: 'objc_msgSend' ret: #ptr
			args: {win. initSel. self constInt: 1 type: #u64. self constInt: 2 type: #u64. self constInt: 1 type: #u8.
				self constFloat: 0.0. self constFloat: 0.0. self constFloat: 100.0. self constFloat: 100.0}
			types: #(#ptr #ptr #u64 #u64 #u8 #f64 #f64 #f64 #f64).
		respB := fn newBlock: 'cr_resp'.
		useDefaultB := fn newBlock: 'cr_query'.
		relCheckB := fn newBlock: 'cr_relchk'.
		relB := fn newBlock: 'cr_rel'.
		self cbr: (self isNotNull: win) true: respB false: doneB.
		blk := respB.
		self cbr: (self isNonZero: (self msgU8: win sel: 'respondsToSelector:' argPtr: sel)) true: useDefaultB false: relCheckB.
		blk := useDefaultB.
		rad := self call: 'objc_msgSend' ret: #f64 args: {win. sel} types: #(#ptr #ptr).
		self storeGlobal: 'samaltak_corner_radius_val' val: rad.
		self br: relCheckB.
		blk := relCheckB.
		self cbr: (self isNotNull: win) true: relB false: doneB.
		blk := relB.
		self msgVoid: win sel: 'release'.
		self br: doneB.
		blk := doneB.
		self ret: (self loadGlobal: 'samaltak_corner_radius_val' type: #f64)
	] value.

	"samaltak_round_corners(id window) -> void"
	self beginFunction: 'samaltak_round_corners' returnType: #void paramTypes: #(#ptr) isStatic: true.
	[
		| win view layer rad clearCol |
		win := self param: 1.
		view := self msgPtr: win sel: 'contentView'.
		self msgVoid: view sel: 'setWantsLayer:' argU8: (self constInt: 1 type: #u8).
		layer := self msgPtr: view sel: 'layer'.
		rad := self call: 'samaltak_system_corner_radius' ret: #f64 args: #() types: #().
		self msgVoid: layer sel: 'setCornerRadius:' argF64: rad.
		self msgVoid: layer sel: 'setMasksToBounds:' argU8: (self constInt: 1 type: #u8).
		self msgVoid: win sel: 'setOpaque:' argU8: (self constInt: 0 type: #u8).
		clearCol := self msgPtr: (self objcClass: 'NSColor') sel: 'clearColor'.
		self msgVoid: win sel: 'setBackgroundColor:' argPtr: clearCol.
		self retVoid
	] value.

	"samaltak_ignore_mouse(id selfObj, SEL cmd, u8 ignores) -> void"
	self beginFunction: 'samaltak_ignore_mouse' returnType: #void paramTypes: #(#ptr #ptr #u8) isStatic: true.
	[
		| sup objCls superCls |
		sup := self alloca: 'super' size: 16.
		objCls := self call: 'object_getClass' ret: #ptr args: {self param: 1} types: #(#ptr).
		superCls := self call: 'class_getSuperclass' ret: #ptr args: {objCls} types: #(#ptr).
		self store: sup val: (self param: 1) offset: 0.
		self store: sup val: superCls offset: 8.
		self call: 'objc_msgSendSuper' ret: #void args: {sup. self param: 2. self constInt: 1 type: #u8} types: #(#ptr #ptr #u8).
		self retVoid
	] value.

	"samaltak_pass_through(id window) -> void"
	self beginFunction: 'samaltak_pass_through' returnType: #void paramTypes: #(#ptr) isStatic: true.
	[
		| win cls allocB setB objCls newCls |
		win := self param: 1.
		cls := self loadGlobal: 'samaltak_pass_through_cls' type: #ptr.
		allocB := fn newBlock: 'pt_alloc'.
		setB := fn newBlock: 'pt_set'.
		self cbr: (self isNull: cls) true: allocB false: setB.
		blk := allocB.
		objCls := self call: 'object_getClass' ret: #ptr args: {win} types: #(#ptr).
		newCls := self call: 'objc_allocateClassPair' ret: #ptr
			args: {objCls. self str: 'SamaltakPassThroughWindow'. self constInt: 0 type: #u64}
			types: #(#ptr #ptr #u64).
		self call: 'class_addMethod' ret: #u8
			args: {newCls. self sel: 'setIgnoresMouseEvents:'. self funcAddr: 'samaltak_ignore_mouse'. self str: 'v@:c'}
			types: #(#ptr #ptr #ptr #ptr).
		self call: 'objc_registerClassPair' ret: #void args: {newCls} types: #(#ptr).
		self storeGlobal: 'samaltak_pass_through_cls' val: newCls.
		self br: setB.
		blk := setB.
		self call: 'object_setClass' ret: #ptr args: {win. self loadGlobal: 'samaltak_pass_through_cls' type: #ptr} types: #(#ptr #ptr).
		self msgVoid: win sel: 'setIgnoresMouseEvents:' argU8: (self constInt: 1 type: #u8).
		self retVoid
	] value
!
emitResizeHelpersA
	"samaltak_resize_pin(id window, u32 edges) -> void"
	self beginFunction: 'samaltak_resize_pin' returnType: #void paramTypes: #(#ptr #u32) isStatic: true.
	[
		| win e cv views gStrAlloca topB botB g1 g2 g3 g4 joinG gravity n iAlloca loopCond loopBody setLayerB nextB doneB iVal sub layer |
		win := self param: 1.
		e := self param: 2.
		cv := self msgPtr: win sel: 'contentView'.
		views := self msgPtr: cv sel: 'subviews'.
		gStrAlloca := self alloca: 'gstr' size: 8.
		topB := fn newBlock: 'pin_top'.
		botB := fn newBlock: 'pin_bot'.
		g1 := fn newBlock: 'pin_br'.
		g2 := fn newBlock: 'pin_bl'.
		g3 := fn newBlock: 'pin_tr'.
		g4 := fn newBlock: 'pin_tl'.
		joinG := fn newBlock: 'pin_join'.
		self cbr: (self isNonZero: (self emit: #and type: #u32 operands: {e. self constInt: 8 type: #u32} aux: nil)) true: botB false: topB.
		blk := botB.
		self cbr: (self isNonZero: (self emit: #and type: #u32 operands: {e. self constInt: 1 type: #u32} aux: nil)) true: g1 false: g2.
		blk := g1. self store: gStrAlloca val: (self str: 'bottomRight') offset: 0. self br: joinG.
		blk := g2. self store: gStrAlloca val: (self str: 'bottomLeft') offset: 0. self br: joinG.
		blk := topB.
		self cbr: (self isNonZero: (self emit: #and type: #u32 operands: {e. self constInt: 1 type: #u32} aux: nil)) true: g3 false: g4.
		blk := g3. self store: gStrAlloca val: (self str: 'topRight') offset: 0. self br: joinG.
		blk := g4. self store: gStrAlloca val: (self str: 'topLeft') offset: 0. self br: joinG.
		blk := joinG.
		gravity := self call: 'samaltak_string' ret: #ptr args: {self load: gStrAlloca type: #ptr offset: 0} types: #(#ptr).
		n := self msgU64: views sel: 'count'.
		iAlloca := self alloca: 'i' size: 8.
		self store: iAlloca val: (self constInt: 0 type: #u64) offset: 0.
		loopCond := fn newBlock: 'pin_cond'.
		loopBody := fn newBlock: 'pin_body'.
		setLayerB := fn newBlock: 'pin_set'.
		nextB := fn newBlock: 'pin_next'.
		doneB := fn newBlock: 'pin_done'.
		self br: loopCond.
		blk := loopCond.
		iVal := self load: iAlloca type: #u64 offset: 0.
		self cbr: (self icmp: #ult a: iVal b: n) true: loopBody false: doneB.
		blk := loopBody.
		sub := self msgPtr: views sel: 'objectAtIndex:' argU64: iVal.
		layer := self msgPtr: sub sel: 'layer'.
		self cbr: (self isNotNull: layer) true: setLayerB false: nextB.
		blk := setLayerB.
		self msgVoid: layer sel: 'setContentsGravity:' argPtr: gravity.
		self br: nextB.
		blk := nextB.
		self store: iAlloca val: (self emit: #add type: #u64 operands: {iVal. self constInt: 1 type: #u64} aux: nil) offset: 0.
		self br: loopCond.
		blk := doneB.
		self retVoid
	] value.

	"samaltak_resize_cursor(u32 edges) -> void"
	self beginFunction: 'samaltak_resize_cursor' returnType: #void paramTypes: #(#u32) isStatic: true.
	[
		| e nameA hasH hasV bothB singleB nwseB neswB ewB nsB joinB cls selAlloca sel fbB fbH fbV setB cur |
		e := self param: 1.
		nameA := self alloca: 'cname' size: 8.
		hasH := self isNonZero: (self emit: #and type: #u32 operands: {e. self constInt: 3 type: #u32} aux: nil).
		hasV := self isNonZero: (self emit: #and type: #u32 operands: {e. self constInt: 12 type: #u32} aux: nil).
		bothB := fn newBlock: 'cur_both'.
		singleB := fn newBlock: 'cur_single'.
		nwseB := fn newBlock: 'cur_nwse'.
		neswB := fn newBlock: 'cur_nesw'.
		ewB := fn newBlock: 'cur_ew'.
		nsB := fn newBlock: 'cur_ns'.
		joinB := fn newBlock: 'cur_join'.
		self cbr: hasH true: (fn newBlock: 'cur_chkV') false: nsB.
		blk := fn blocks last.
		self cbr: hasV true: bothB false: ewB.
		blk := bothB.
		self cbr: (self icmp: #eq
			a: (self isNonZero: (self emit: #and type: #u32 operands: {e. self constInt: 1 type: #u32} aux: nil))
			b: (self isNonZero: (self emit: #and type: #u32 operands: {e. self constInt: 8 type: #u32} aux: nil)))
			true: nwseB false: neswB.
		blk := nwseB. self store: nameA val: (self str: '_windowResizeNorthWestSouthEastCursor') offset: 0. self br: joinB.
		blk := neswB. self store: nameA val: (self str: '_windowResizeNorthEastSouthWestCursor') offset: 0. self br: joinB.
		blk := ewB. self store: nameA val: (self str: '_windowResizeEastWestCursor') offset: 0. self br: joinB.
		blk := nsB. self store: nameA val: (self str: '_windowResizeNorthSouthCursor') offset: 0. self br: joinB.
		blk := joinB.
		cls := self objcClass: 'NSCursor'.
		selAlloca := self alloca: 'csel' size: 8.
		sel := self call: 'sel_registerName' ret: #ptr args: {self load: nameA type: #ptr offset: 0} types: #(#ptr).
		self store: selAlloca val: sel offset: 0.
		fbB := fn newBlock: 'cur_fb'.
		fbH := fn newBlock: 'cur_fbH'.
		fbV := fn newBlock: 'cur_fbV'.
		setB := fn newBlock: 'cur_set'.
		self cbr: (self isNonZero: (self msgU8: cls sel: 'respondsToSelector:' argPtr: sel)) true: setB false: fbB.
		blk := fbB.
		self cbr: hasH true: fbH false: fbV.
		blk := fbH. self store: selAlloca val: (self sel: 'resizeLeftRightCursor') offset: 0. self br: setB.
		blk := fbV. self store: selAlloca val: (self sel: 'resizeUpDownCursor') offset: 0. self br: setB.
		blk := setB.
		cur := self call: 'objc_msgSend' ret: #ptr args: {cls. self load: selAlloca type: #ptr offset: 0} types: #(#ptr #ptr).
		self msgVoid: cur sel: 'set'.
		self retVoid
	] value.

	"samaltak_resize_edges_at(id window, f64 mx, f64 my) -> u32"
	self beginFunction: 'samaltak_resize_edges_at' returnType: #u32 paramTypes: #(#ptr #f64 #f64) isStatic: true.
	[
		| win mx my style cv fv inReg cornerSel frameA ptA ret0 okStyle ok1 ok2 ok3 ok4 px py fw fh corner dl dr db dt edgesA minH minV chkV chkEmpty pickH pickV doneB |
		win := self param: 1. mx := self param: 2. my := self param: 3.
		style := self msgU64: win sel: 'styleMask'.
		cv := self msgPtr: win sel: 'contentView'.
		fv := self msgPtr: cv sel: 'superview'.
		ret0 := fn newBlock: 're_ret0'.
		okStyle := fn newBlock: 're_okStyle'.
		ok1 := fn newBlock: 're_ok1'.
		ok2 := fn newBlock: 're_ok2'.
		ok3 := fn newBlock: 're_ok3'.
		ok4 := fn newBlock: 're_ok4'.
		"Check titled (1) & resizable (8) & not fullscreen (1<<14) & fv ~= nil"
		self cbr: (self isZero: (self emit: #and type: #u64 operands: {style. self constInt: 1 type: #u64} aux: nil)) true: ret0 false: okStyle.
		blk := okStyle.
		self cbr: (self isZero: (self emit: #and type: #u64 operands: {style. self constInt: 8 type: #u64} aux: nil)) true: ret0 false: ok1.
		blk := ok1.
		self cbr: (self isNonZero: (self emit: #and type: #u64 operands: {style. self constInt: 16384 type: #u64} aux: nil)) true: ret0 false: ok2.
		blk := ok2.
		self cbr: (self isNull: fv) true: ret0 false: ok3.
		blk := ok3.
		inReg := self sel: '_isInResizeRegion:'.
		cornerSel := self sel: '_windowResizeCornerThickness'.
		self cbr: (self isZero: (self msgU8: fv sel: 'respondsToSelector:' argPtr: inReg)) true: ret0 false: ok4.
		blk := ok4.
		self cbr: (self isZero: (self msgU8: fv sel: 'respondsToSelector:' argPtr: cornerSel)) true: ret0 false: (fn newBlock: 're_inreg').
		blk := fn blocks last.
		frameA := self alloca: 'f' size: 32.
		ptA := self alloca: 'pt' size: 16.
		self call: 'samaltak_objc_rect' ret: #void args: {win. self sel: 'frame'. frameA} types: #(#ptr #ptr #ptr).
		px := self emit: #fsub type: #f64 operands: {mx. self load: frameA type: #f64 offset: 0} aux: nil.
		py := self emit: #fsub type: #f64 operands: {my. self load: frameA type: #f64 offset: 8} aux: nil.
		fw := self load: frameA type: #f64 offset: 16.
		fh := self load: frameA type: #f64 offset: 24.
		self call: 'samaltak_objc_convert_pt' ret: #void
			args: {fv. self sel: 'convertPoint:fromView:'. self constInt: 0 type: #ptr. ptA. px. py}
			types: #(#ptr #ptr #ptr #ptr #f64 #f64).
		self cbr: (self isZero: (self call: 'objc_msgSend' ret: #u8
			args: {fv. inReg. self load: ptA type: #f64 offset: 0. self load: ptA type: #f64 offset: 8}
			types: #(#ptr #ptr #f64 #f64))) true: ret0 false: (fn newBlock: 're_calc').
		blk := fn blocks last.
		corner := self call: 'objc_msgSend' ret: #f64 args: {fv. cornerSel} types: #(#ptr #ptr).
		dl := px.
		dr := self emit: #fsub type: #f64 operands: {fw. px} aux: nil.
		db := py.
		dt := self emit: #fsub type: #f64 operands: {fh. py} aux: nil.
		minH := self call: 'fmin' ret: #f64 args: {dl. dr} types: #(#f64 #f64).
		minV := self call: 'fmin' ret: #f64 args: {db. dt} types: #(#f64 #f64).
		edgesA := self alloca: 'edges' size: 4.
		self store: edgesA val: (self constInt: 0 type: #u32) offset: 0.
		chkV := fn newBlock: 're_chkV'.
		chkEmpty := fn newBlock: 're_chkE'.
		pickH := fn newBlock: 're_pickH'.
		pickV := fn newBlock: 're_pickV'.
		doneB := fn newBlock: 're_done'.
		self cbr: (self fcmp: #lt a: minH b: corner) true: (fn newBlock: 're_setH') false: chkV.
		blk := fn blocks last.
		self cbr: (self fcmp: #le a: dl b: dr) true: (fn newBlock: 're_e1') false: (fn newBlock: 're_e2').
		blk := fn blocks at: fn blocks size - 1.
		self store: edgesA val: (self constInt: 1 type: #u32) offset: 0. self br: chkV.
		blk := fn blocks last.
		self store: edgesA val: (self constInt: 2 type: #u32) offset: 0. self br: chkV.
		blk := chkV.
		self cbr: (self fcmp: #lt a: minV b: corner) true: (fn newBlock: 're_setV') false: chkEmpty.
		blk := fn blocks last.
		self cbr: (self fcmp: #le a: db b: dt) true: (fn newBlock: 're_e4') false: (fn newBlock: 're_e8').
		blk := fn blocks at: fn blocks size - 1.
		self store: edgesA val: (self emit: #or type: #u32 operands: {self load: edgesA type: #u32 offset: 0. self constInt: 4 type: #u32} aux: nil) offset: 0. self br: chkEmpty.
		blk := fn blocks last.
		self store: edgesA val: (self emit: #or type: #u32 operands: {self load: edgesA type: #u32 offset: 0. self constInt: 8 type: #u32} aux: nil) offset: 0. self br: chkEmpty.
		blk := chkEmpty.
		self cbr: (self isZero: (self load: edgesA type: #u32 offset: 0)) true: (fn newBlock: 're_pick') false: doneB.
		blk := fn blocks last.
		self cbr: (self fcmp: #le a: minH b: minV) true: pickH false: pickV.
		blk := pickH.
		self cbr: (self fcmp: #le a: dl b: dr) true: (fn newBlock: 're_p1') false: (fn newBlock: 're_p2').
		blk := fn blocks at: fn blocks size - 1. self store: edgesA val: (self constInt: 1 type: #u32) offset: 0. self br: doneB.
		blk := fn blocks last. self store: edgesA val: (self constInt: 2 type: #u32) offset: 0. self br: doneB.
		blk := pickV.
		self cbr: (self fcmp: #le a: db b: dt) true: (fn newBlock: 're_p4') false: (fn newBlock: 're_p8').
		blk := fn blocks at: fn blocks size - 1. self store: edgesA val: (self constInt: 4 type: #u32) offset: 0. self br: doneB.
		blk := fn blocks last. self store: edgesA val: (self constInt: 8 type: #u32) offset: 0. self br: doneB.
		blk := doneB.
		self ret: (self load: edgesA type: #u32 offset: 0).
		blk := ret0.
		self ret: (self constInt: 0 type: #u32)
	] value
!
emitResizeHelpersB
	"samaltak_resize_request(f64 mx, f64 my) -> void"
	self beginFunction: 'samaltak_resize_request' returnType: #void paramTypes: #(#f64 #f64) isStatic: true.
	[
		| win minA maxA dx dy wA hA e b2 b4 b8 bEnd w h |
		win := self loadGlobal: 'samaltak_resizing' type: #ptr.
		minA := self alloca: 'min' size: 16.
		maxA := self alloca: 'max' size: 16.
		self call: 'samaltak_objc_pair' ret: #void args: {win. self sel: 'contentMinSize'. minA} types: #(#ptr #ptr #ptr).
		self call: 'samaltak_objc_pair' ret: #void args: {win. self sel: 'contentMaxSize'. maxA} types: #(#ptr #ptr #ptr).
		dx := self emit: #fsub type: #f64 operands: {self param: 1. self loadGlobal: 'samaltak_resize_mouse' type: #f64 offset: 0} aux: nil.
		dy := self emit: #fsub type: #f64 operands: {self param: 2. self loadGlobal: 'samaltak_resize_mouse' type: #f64 offset: 8} aux: nil.
		wA := self alloca: 'w' size: 8.
		hA := self alloca: 'h' size: 8.
		self store: wA val: (self emit: #fsub type: #f64 operands: {self loadGlobal: 'samaltak_resize_frame' type: #f64 offset: 16. self loadGlobal: 'samaltak_resize_decoration' type: #f64 offset: 0} aux: nil) offset: 0.
		self store: hA val: (self emit: #fsub type: #f64 operands: {self loadGlobal: 'samaltak_resize_frame' type: #f64 offset: 24. self loadGlobal: 'samaltak_resize_decoration' type: #f64 offset: 8} aux: nil) offset: 0.
		e := self loadGlobal: 'samaltak_resize_edges' type: #u32.
		b2 := fn newBlock: 'rq_e2'.
		b4 := fn newBlock: 'rq_e4'.
		b8 := fn newBlock: 'rq_e8'.
		bEnd := fn newBlock: 'rq_end'.
		self cbr: (self isNonZero: (self emit: #and type: #u32 operands: {e. self constInt: 1 type: #u32} aux: nil)) true: (fn newBlock: 'rq_1') false: b2.
		blk := fn blocks last.
		self store: wA val: (self emit: #fsub type: #f64 operands: {self load: wA type: #f64 offset: 0. dx} aux: nil) offset: 0. self br: b2.
		blk := b2.
		self cbr: (self isNonZero: (self emit: #and type: #u32 operands: {e. self constInt: 2 type: #u32} aux: nil)) true: (fn newBlock: 'rq_2') false: b4.
		blk := fn blocks last.
		self store: wA val: (self emit: #fadd type: #f64 operands: {self load: wA type: #f64 offset: 0. dx} aux: nil) offset: 0. self br: b4.
		blk := b4.
		self cbr: (self isNonZero: (self emit: #and type: #u32 operands: {e. self constInt: 4 type: #u32} aux: nil)) true: (fn newBlock: 'rq_4') false: b8.
		blk := fn blocks last.
		self store: hA val: (self emit: #fsub type: #f64 operands: {self load: hA type: #f64 offset: 0. dy} aux: nil) offset: 0. self br: b8.
		blk := b8.
		self cbr: (self isNonZero: (self emit: #and type: #u32 operands: {e. self constInt: 8 type: #u32} aux: nil)) true: (fn newBlock: 'rq_8') false: bEnd.
		blk := fn blocks last.
		self store: hA val: (self emit: #fadd type: #f64 operands: {self load: hA type: #f64 offset: 0. dy} aux: nil) offset: 0. self br: bEnd.
		blk := bEnd.
		w := self call: 'round' ret: #f64 args: {self load: wA type: #f64 offset: 0} types: #(#f64).
		w := self call: 'fmax' ret: #f64 args: {w. self call: 'fmax' ret: #f64 args: {self load: minA type: #f64 offset: 0. self constFloat: 1.0} types: #(#f64 #f64)} types: #(#f64 #f64).
		w := self call: 'fmin' ret: #f64 args: {w. self load: maxA type: #f64 offset: 0} types: #(#f64 #f64).
		h := self call: 'round' ret: #f64 args: {self load: hA type: #f64 offset: 0} types: #(#f64).
		h := self call: 'fmax' ret: #f64 args: {h. self call: 'fmax' ret: #f64 args: {self load: minA type: #f64 offset: 8. self constFloat: 1.0} types: #(#f64 #f64)} types: #(#f64 #f64).
		h := self call: 'fmin' ret: #f64 args: {h. self load: maxA type: #f64 offset: 8} types: #(#f64 #f64).
		self storeGlobal: 'samaltak_resize_requested' val: w offset: 0.
		self storeGlobal: 'samaltak_resize_requested' val: h offset: 8.
		self retVoid
	] value.

	"samaltak_resize_apply(f64 cw, f64 ch) -> void"
	self beginFunction: 'samaltak_resize_apply' returnType: #void paramTypes: #(#f64 #f64) isStatic: true.
	[
		| sx sy sw sh e fw fh oxA oyA x1 x2 yChk y1 y2 applyB |
		sx := self loadGlobal: 'samaltak_resize_frame' type: #f64 offset: 0.
		sy := self loadGlobal: 'samaltak_resize_frame' type: #f64 offset: 8.
		sw := self loadGlobal: 'samaltak_resize_frame' type: #f64 offset: 16.
		sh := self loadGlobal: 'samaltak_resize_frame' type: #f64 offset: 24.
		e := self loadGlobal: 'samaltak_resize_edges' type: #u32.
		fw := self emit: #fadd type: #f64 operands: {self param: 1. self loadGlobal: 'samaltak_resize_decoration' type: #f64 offset: 0} aux: nil.
		fh := self emit: #fadd type: #f64 operands: {self param: 2. self loadGlobal: 'samaltak_resize_decoration' type: #f64 offset: 8} aux: nil.
		oxA := self alloca: 'ox' size: 8.
		oyA := self alloca: 'oy' size: 8.
		x1 := fn newBlock: 'ra_x1'. x2 := fn newBlock: 'ra_x2'. yChk := fn newBlock: 'ra_ychk'.
		y1 := fn newBlock: 'ra_y1'. y2 := fn newBlock: 'ra_y2'. applyB := fn newBlock: 'ra_go'.
		self cbr: (self isNonZero: (self emit: #and type: #u32 operands: {e. self constInt: 1 type: #u32} aux: nil)) true: x1 false: x2.
		blk := x1.
		self store: oxA val: (self emit: #fsub type: #f64 operands: {self emit: #fadd type: #f64 operands: {sx. sw} aux: nil. fw} aux: nil) offset: 0. self br: yChk.
		blk := x2.
		self store: oxA val: sx offset: 0. self br: yChk.
		blk := yChk.
		self cbr: (self isNonZero: (self emit: #and type: #u32 operands: {e. self constInt: 8 type: #u32} aux: nil)) true: y1 false: y2.
		blk := y1.
		self store: oyA val: sy offset: 0. self br: applyB.
		blk := y2.
		self store: oyA val: (self emit: #fsub type: #f64 operands: {self emit: #fadd type: #f64 operands: {sy. sh} aux: nil. fh} aux: nil) offset: 0. self br: applyB.
		blk := applyB.
		self call: 'objc_msgSend' ret: #void
			args: {self loadGlobal: 'samaltak_resizing' type: #ptr. self sel: 'setFrame:display:'. self constInt: 1 type: #u8.
				self load: oxA type: #f64 offset: 0. self load: oyA type: #f64 offset: 0. fw. fh}
			types: #(#ptr #ptr #u8 #f64 #f64 #f64 #f64).
		self retVoid
	] value.

	"samaltak_resize_end() -> void"
	self beginFunction: 'samaltak_resize_end' returnType: #void paramTypes: #() isStatic: true.
	[
		self storeGlobal: 'samaltak_resizing' val: (self constInt: 0 type: #ptr).
		self storeGlobal: 'samaltak_resizing_sdl' val: (self constInt: 0 type: #ptr).
		self retVoid
	] value
!
emitResizeHelpersC
	"samaltak_resize_event(id event, u64 type) -> bool"
	self beginFunction: 'samaltak_resize_event' returnType: #bool paramTypes: #(#ptr #u64) isStatic: true.
	[
		| ev ty downB otherB retFalse win mA edges sw prevChk prevApply startB fA cvA cw ch activeChk dragChk upB doneTrue |
		ev := self param: 1. ty := self param: 2.
		downB := fn newBlock: 'rev_down'.
		otherB := fn newBlock: 'rev_other'.
		retFalse := fn newBlock: 'rev_false'.
		doneTrue := fn newBlock: 'rev_true'.
		self cbr: (self icmp: #eq a: ty b: (self constInt: 1 type: #u64)) true: downB false: otherB.
		blk := downB.
		win := self msgPtr: ev sel: 'window'.
		self cbr: (self isNull: win) true: retFalse false: (fn newBlock: 'rev_haswin').
		blk := fn blocks last.
		mA := self alloca: 'm' size: 16.
		self call: 'samaltak_objc_pair' ret: #void args: {self objcClass: 'NSEvent'. self sel: 'mouseLocation'. mA} types: #(#ptr #ptr #ptr).
		edges := self call: 'samaltak_resize_edges_at' ret: #u32
			args: {win. self load: mA type: #f64 offset: 0. self load: mA type: #f64 offset: 8}
			types: #(#ptr #f64 #f64).
		self cbr: (self isZero: edges) true: retFalse false: (fn newBlock: 'rev_hasedge').
		blk := fn blocks last.
		sw := self call: 'samaltak_sdl_window' ret: #ptr args: {win} types: #(#ptr).
		prevChk := fn newBlock: 'rev_prevchk'.
		prevApply := fn newBlock: 'rev_prevapply'.
		startB := fn newBlock: 'rev_start'.
		self cbr: (self isNull: sw) true: retFalse false: prevChk.
		blk := prevChk.
		self cbr: (self isNotNull: (self loadGlobal: 'samaltak_resizing' type: #ptr)) true: prevApply false: startB.
		blk := prevApply.
		self call: 'samaltak_resize_apply' ret: #void
			args: {self loadGlobal: 'samaltak_resize_sent' type: #f64 offset: 0. self loadGlobal: 'samaltak_resize_sent' type: #f64 offset: 8}
			types: #(#f64 #f64).
		self br: startB.
		blk := startB.
		self storeGlobal: 'samaltak_resizing' val: win.
		self storeGlobal: 'samaltak_resizing_sdl' val: sw.
		self storeGlobal: 'samaltak_resize_edges' val: edges.
		fA := self globalAddr: 'samaltak_resize_frame'.
		self call: 'samaltak_objc_rect' ret: #void args: {win. self sel: 'frame'. fA} types: #(#ptr #ptr #ptr).
		cvA := self alloca: 'cvf' size: 32.
		self call: 'samaltak_objc_rect' ret: #void args: {self msgPtr: win sel: 'contentView'. self sel: 'frame'. cvA} types: #(#ptr #ptr #ptr).
		cw := self load: cvA type: #f64 offset: 16.
		ch := self load: cvA type: #f64 offset: 24.
		self storeGlobal: 'samaltak_resize_decoration' val: (self emit: #fsub type: #f64 operands: {self loadGlobal: 'samaltak_resize_frame' type: #f64 offset: 16. cw} aux: nil) offset: 0.
		self storeGlobal: 'samaltak_resize_decoration' val: (self emit: #fsub type: #f64 operands: {self loadGlobal: 'samaltak_resize_frame' type: #f64 offset: 24. ch} aux: nil) offset: 8.
		self storeGlobal: 'samaltak_resize_mouse' val: (self load: mA type: #f64 offset: 0) offset: 0.
		self storeGlobal: 'samaltak_resize_mouse' val: (self load: mA type: #f64 offset: 8) offset: 8.
		self storeGlobal: 'samaltak_resize_requested' val: cw offset: 0.
		self storeGlobal: 'samaltak_resize_requested' val: ch offset: 8.
		self storeGlobal: 'samaltak_resize_sent' val: cw offset: 0.
		self storeGlobal: 'samaltak_resize_sent' val: ch offset: 8.
		self storeGlobal: 'samaltak_resize_released' val: (self constInt: 0 type: #u8).
		self call: 'samaltak_resize_pin' ret: #void args: {win. edges} types: #(#ptr #u32).
		self call: 'samaltak_resize_cursor' ret: #void args: {edges} types: #(#u32).
		self br: doneTrue.
		blk := otherB.
		activeChk := fn newBlock: 'rev_act'.
		dragChk := fn newBlock: 'rev_drag'.
		upB := fn newBlock: 'rev_up'.
		self cbr: (self isNull: (self loadGlobal: 'samaltak_resizing' type: #ptr)) true: retFalse false: activeChk.
		blk := activeChk.
		self cbr: (self isNonZero: (self loadGlobal: 'samaltak_resize_released' type: #u8)) true: retFalse false: dragChk.
		blk := dragChk.
		self cbr: (self emit: #or type: #bool operands: {self icmp: #eq a: ty b: (self constInt: 6 type: #u64). self icmp: #eq a: ty b: (self constInt: 2 type: #u64)} aux: nil)
			true: (fn newBlock: 'rev_doDrag') false: retFalse.
		blk := fn blocks last.
		mA := self alloca: 'm2' size: 16.
		self call: 'samaltak_objc_pair' ret: #void args: {self objcClass: 'NSEvent'. self sel: 'mouseLocation'. mA} types: #(#ptr #ptr #ptr).
		self call: 'samaltak_resize_request' ret: #void args: {self load: mA type: #f64 offset: 0. self load: mA type: #f64 offset: 8} types: #(#f64 #f64).
		self call: 'samaltak_resize_cursor' ret: #void args: {self loadGlobal: 'samaltak_resize_edges' type: #u32} types: #(#u32).
		self cbr: (self icmp: #eq a: ty b: (self constInt: 2 type: #u64)) true: upB false: doneTrue.
		blk := upB.
		self storeGlobal: 'samaltak_resize_released' val: (self constInt: 1 type: #u8).
		self storeGlobal: 'samaltak_resize_released_at' val: (self call: 'SDL_GetTicks' ret: #u64 args: #() types: #()).
		self msgVoid: (self msgPtr: (self objcClass: 'NSCursor') sel: 'arrowCursor') sel: 'set'.
		self br: doneTrue.
		blk := doneTrue.
		self ret: (self constInt: 1 type: #bool).
		blk := retFalse.
		self ret: (self constInt: 0 type: #bool)
	] value.

	"samaltak_resize_hover(id event) -> void"
	self beginFunction: 'samaltak_resize_hover' returnType: #void paramTypes: #(#ptr) isStatic: true.
	[
		| win edgesA chkB calcB actB clearChkB clearB doneB mA e |
		win := self msgPtr: (self param: 1) sel: 'window'.
		edgesA := self alloca: 'he' size: 4.
		self store: edgesA val: (self constInt: 0 type: #u32) offset: 0.
		chkB := fn newBlock: 'hov_chk'.
		calcB := fn newBlock: 'hov_calc'.
		actB := fn newBlock: 'hov_act'.
		clearChkB := fn newBlock: 'hov_clrchk'.
		clearB := fn newBlock: 'hov_clr'.
		doneB := fn newBlock: 'hov_done'.
		self cbr: (self isNotNull: win) true: chkB false: actB.
		blk := chkB.
		self cbr: (self isNull: (self loadGlobal: 'samaltak_resizing' type: #ptr)) true: calcB false: actB.
		blk := calcB.
		mA := self alloca: 'hm' size: 16.
		self call: 'samaltak_objc_pair' ret: #void args: {self objcClass: 'NSEvent'. self sel: 'mouseLocation'. mA} types: #(#ptr #ptr #ptr).
		self store: edgesA val: (self call: 'samaltak_resize_edges_at' ret: #u32 args: {win. self load: mA type: #f64 offset: 0. self load: mA type: #f64 offset: 8} types: #(#ptr #f64 #f64)) offset: 0.
		self br: actB.
		blk := actB.
		e := self load: edgesA type: #u32 offset: 0.
		self cbr: (self isNonZero: e) true: (fn newBlock: 'hov_set') false: clearChkB.
		blk := fn blocks last.
		self call: 'samaltak_resize_cursor' ret: #void args: {e} types: #(#u32).
		self storeGlobal: 'samaltak_hover_shown' val: (self constInt: 1 type: #u8).
		self br: doneB.
		blk := clearChkB.
		self cbr: (self isNonZero: (self loadGlobal: 'samaltak_hover_shown' type: #u8)) true: clearB false: doneB.
		blk := clearB.
		self call: 'SDL_SetCursor' ret: #u8 args: {self constInt: 0 type: #ptr} types: #(#ptr).
		self storeGlobal: 'samaltak_hover_shown' val: (self constInt: 0 type: #u8).
		self br: doneB.
		blk := doneB.
		self retVoid
	] value.

	"samaltak_live_pin(id event) -> void"
	self beginFunction: 'samaltak_live_pin' returnType: #void paramTypes: #(#ptr) isStatic: true.
	[
		| win doneB mA e |
		win := self msgPtr: (self param: 1) sel: 'window'.
		doneB := fn newBlock: 'lp_done'.
		self cbr: (self isNull: win) true: doneB false: (fn newBlock: 'lp_go').
		blk := fn blocks last.
		mA := self alloca: 'lpm' size: 16.
		self call: 'samaltak_objc_pair' ret: #void args: {self objcClass: 'NSEvent'. self sel: 'mouseLocation'. mA} types: #(#ptr #ptr #ptr).
		e := self call: 'samaltak_resize_edges_at' ret: #u32 args: {win. self load: mA type: #f64 offset: 0. self load: mA type: #f64 offset: 8} types: #(#ptr #f64 #f64).
		self cbr: (self isNonZero: e) true: (fn newBlock: 'lp_pin') false: doneB.
		blk := fn blocks last.
		self call: 'samaltak_resize_pin' ret: #void args: {win. e} types: #(#ptr #u32).
		self br: doneB.
		blk := doneB.
		self retVoid
	] value
!
emitResizeHelpersD
	"samaltak_send_event(id receiver, SEL selector, id event) -> void"
	self beginFunction: 'samaltak_send_event' returnType: #void paramTypes: #(#ptr #ptr #ptr) isStatic: true.
	[
		| recv sel ev ty vmB noVmB afterResizeB scrollB keyChkB keyB normB afterSendB hovB doneB origImp flags saved modsA m |
		recv := self param: 1. sel := self param: 2. ev := self param: 3.
		ty := self msgU64: ev sel: 'type'.
		vmB := fn newBlock: 'se_vm'.
		noVmB := fn newBlock: 'se_novm'.
		afterResizeB := fn newBlock: 'se_afterRes'.
		scrollB := fn newBlock: 'se_scroll'.
		keyChkB := fn newBlock: 'se_keychk'.
		keyB := fn newBlock: 'se_key'.
		normB := fn newBlock: 'se_norm'.
		afterSendB := fn newBlock: 'se_afterSend'.
		hovB := fn newBlock: 'se_hov'.
		doneB := fn newBlock: 'se_done'.
		self cbr: (self isNotNull: (self loadGlobal: 'samaltak_vm_sp' type: #ptr)) true: vmB false: noVmB.
		blk := vmB.
		self cbr: (self icmp: #eq a: ty b: (self constInt: 1 type: #u64)) true: (fn newBlock: 'se_lpin') false: afterResizeB.
		blk := fn blocks last.
		self call: 'samaltak_live_pin' ret: #void args: {ev} types: #(#ptr).
		self br: afterResizeB.
		blk := noVmB.
		self cbr: (self call: 'samaltak_resize_event' ret: #bool args: {ev. ty} types: #(#ptr #u64)) true: doneB false: afterResizeB.
		blk := afterResizeB.
		self cbr: (self icmp: #eq a: ty b: (self constInt: 22 type: #u64)) true: scrollB false: keyChkB.
		blk := scrollB.
		self cbr: (self isNonZero: (self msgU8: ev sel: 'hasPreciseScrollingDeltas'))
			true: (fn newBlock: 'se_sc10') false: (fn newBlock: 'se_sc0').
		blk := fn blocks at: fn blocks size - 1.
		self storeGlobal: 'samaltak_wheel_scale' val: (self constFloat: 10.0). self br: keyChkB.
		blk := fn blocks last.
		self storeGlobal: 'samaltak_wheel_scale' val: (self constFloat: 0.0). self br: keyChkB.
		blk := keyChkB.
		self cbr: (self emit: #or type: #bool operands: {self icmp: #eq a: ty b: (self constInt: 10 type: #u64). self icmp: #eq a: ty b: (self constInt: 11 type: #u64)} aux: nil)
			true: keyB false: normB.
		blk := keyB.
		flags := self msgU64: ev sel: 'modifierFlags'.
		saved := self call: 'SDL_GetModState' ret: #u16 args: #() types: #().
		modsA := self alloca: 'mods' size: 2.
		self store: modsA val: (self emit: #and type: #u16 operands: {saved. self constInt: (16rFFFF bitXor: 16r2FC3) type: #u16} aux: nil) offset: 0.
		"Bit 16: CAPS (0x2000)"
		self emitModBit: 16 flags: flags saved: saved mask: 16r2000 fallback: 16r2000 modsAlloca: modsA.
		"Bit 17: SHIFT (0x0003 / LSHIFT 0x0001)"
		self emitModBit: 17 flags: flags saved: saved mask: 16r0003 fallback: 16r0001 modsAlloca: modsA.
		"Bit 18: CTRL (0x00C0 / LCTRL 0x0040)"
		self emitModBit: 18 flags: flags saved: saved mask: 16r00C0 fallback: 16r0040 modsAlloca: modsA.
		"Bit 19: ALT (0x0300 / LALT 0x0100)"
		self emitModBit: 19 flags: flags saved: saved mask: 16r0300 fallback: 16r0100 modsAlloca: modsA.
		"Bit 20: GUI (0x0C00 / LGUI 0x0400)"
		self emitModBit: 20 flags: flags saved: saved mask: 16r0C00 fallback: 16r0400 modsAlloca: modsA.
		m := self load: modsA type: #u16 offset: 0.
		self call: 'SDL_SetModState' ret: #void args: {m} types: #(#u16).
		origImp := self loadGlobal: 'samaltak_application_send_event' type: #ptr.
		self callInd: origImp ret: #void args: {recv. sel. ev} types: #(#ptr #ptr #ptr).
		self call: 'SDL_SetModState' ret: #void args: {saved} types: #(#u16).
		self br: afterSendB.
		blk := normB.
		origImp := self loadGlobal: 'samaltak_application_send_event' type: #ptr.
		self callInd: origImp ret: #void args: {recv. sel. ev} types: #(#ptr #ptr #ptr).
		self br: afterSendB.
		blk := afterSendB.
		self cbr: (self emit: #or type: #bool operands: {self icmp: #eq a: ty b: (self constInt: 5 type: #u64). self icmp: #eq a: ty b: (self constInt: 17 type: #u64)} aux: nil)
			true: hovB false: doneB.
		blk := hovB.
		self call: 'samaltak_resize_hover' ret: #void args: {ev} types: #(#ptr).
		self br: doneB.
		blk := doneB.
		self retVoid
	] value.

	"samaltak_await_server(id window) -> void"
	self beginFunction: 'samaltak_await_server' returnType: #void paramTypes: #(#ptr) isStatic: true.
	[
		| win fA fw fh start loopObj past loopB list hasItemB relB chkB doneB winNum listCnt info bounds wObj hObj sw sh dw dh elapsed |
		win := self param: 1.
		fA := self alloca: 'af' size: 32.
		self call: 'samaltak_objc_rect' ret: #void args: {win. self sel: 'frame'. fA} types: #(#ptr #ptr #ptr).
		fw := self load: fA type: #f64 offset: 16.
		fh := self load: fA type: #f64 offset: 24.
		start := self call: 'SDL_GetTicksNS' ret: #u64 args: #() types: #().
		loopObj := self msgPtr: (self objcClass: 'NSRunLoop') sel: 'currentRunLoop'.
		past := self msgPtr: (self objcClass: 'NSDate') sel: 'distantPast'.
		loopB := fn newBlock: 'aw_loop'.
		hasItemB := fn newBlock: 'aw_item'.
		relB := fn newBlock: 'aw_rel'.
		chkB := fn newBlock: 'aw_chk'.
		doneB := fn newBlock: 'aw_done'.
		self br: loopB.
		blk := loopB.
		winNum := self emit: #trunc type: #u32 operands: {self msgI64: win sel: 'windowNumber'} aux: nil.
		list := self call: 'CGWindowListCopyWindowInfo' ret: #ptr args: {self constInt: 8 type: #u32. winNum} types: #(#u32 #u32).
		sw := self alloca: 'sw' size: 8.
		sh := self alloca: 'sh' size: 8.
		self store: sw val: (self constFloat: 0.0) offset: 0.
		self store: sh val: (self constFloat: 0.0) offset: 0.
		self cbr: (self isNotNull: list) true: (fn newBlock: 'aw_cnt') false: chkB.
		blk := fn blocks last.
		listCnt := self msgU64: list sel: 'count'.
		self cbr: (self icmp: #ugt a: listCnt b: (self constInt: 0 type: #u64)) true: hasItemB false: relB.
		blk := hasItemB.
		info := self msgPtr: list sel: 'objectAtIndex:' argU64: (self constInt: 0 type: #u64).
		bounds := self msgPtr: info sel: 'objectForKey:' argPtr: (self call: 'samaltak_string' ret: #ptr args: {self str: 'kCGWindowBounds'} types: #(#ptr)).
		wObj := self msgPtr: bounds sel: 'objectForKey:' argPtr: (self call: 'samaltak_string' ret: #ptr args: {self str: 'Width'} types: #(#ptr)).
		hObj := self msgPtr: bounds sel: 'objectForKey:' argPtr: (self call: 'samaltak_string' ret: #ptr args: {self str: 'Height'} types: #(#ptr)).
		self store: sw val: (self msgF64: wObj sel: 'doubleValue') offset: 0.
		self store: sh val: (self msgF64: hObj sel: 'doubleValue') offset: 0.
		self br: relB.
		blk := relB.
		self msgVoid: list sel: 'release'.
		self br: chkB.
		blk := chkB.
		dw := self emit: #fabs type: #f64 operands: {self emit: #fsub type: #f64 operands: {self load: sw type: #f64 offset: 0. fw} aux: nil} aux: nil.
		dh := self emit: #fabs type: #f64 operands: {self emit: #fsub type: #f64 operands: {self load: sh type: #f64 offset: 0. fh} aux: nil} aux: nil.
		elapsed := self emit: #sub type: #u64 operands: {self call: 'SDL_GetTicksNS' ret: #u64 args: #() types: #(). start} aux: nil.
		self cbr: (self emit: #or type: #bool operands: {
			self emit: #and type: #bool operands: {self fcmp: #lt a: dw b: (self constFloat: 0.5). self fcmp: #lt a: dh b: (self constFloat: 0.5)} aux: nil.
			self icmp: #ugt a: elapsed b: (self constInt: 50000000 type: #u64)} aux: nil)
			true: doneB false: (fn newBlock: 'aw_step').
		blk := fn blocks last.
		self call: 'objc_msgSend' ret: #u8
			args: {loopObj. self sel: 'runMode:beforeDate:'. self call: 'samaltak_string' ret: #ptr args: {self str: 'kCFRunLoopDefaultMode'} types: #(#ptr). past}
			types: #(#ptr #ptr #ptr #ptr).
		self br: loopB.
		blk := doneB.
		self retVoid
	] value
!
emitModBit: bitNum flags: flags saved: saved mask: maskVal fallback: fbVal modsAlloca: modsA
	| setB skipB hasSaved savedPart addVal cur |
	setB := fn newBlock: 'mb_set'.
	skipB := fn newBlock: 'mb_skip'.
	self cbr: (self isNonZero: (self emit: #and type: #u64 operands: {flags. self constInt: (1 bitShift: bitNum) type: #u64} aux: nil))
		true: setB false: skipB.
	blk := setB.
	savedPart := self emit: #and type: #u16 operands: {saved. self constInt: maskVal type: #u16} aux: nil.
	hasSaved := self isNonZero: savedPart.
	maskVal = fbVal
		ifTrue: [
			cur := self load: modsA type: #u16 offset: 0.
			self store: modsA val: (self emit: #or type: #u16 operands: {cur. self constInt: fbVal type: #u16} aux: nil) offset: 0.
			self br: skipB]
		ifFalse: [
			| useSavedB useFbB |
			useSavedB := fn newBlock: 'mb_sv'.
			useFbB := fn newBlock: 'mb_fb'.
			self cbr: hasSaved true: useSavedB false: useFbB.
			blk := useSavedB.
			cur := self load: modsA type: #u16 offset: 0.
			self store: modsA val: (self emit: #or type: #u16 operands: {cur. savedPart} aux: nil) offset: 0.
			self br: skipB.
			blk := useFbB.
			cur := self load: modsA type: #u16 offset: 0.
			self store: modsA val: (self emit: #or type: #u16 operands: {cur. self constInt: fbVal type: #u16} aux: nil) offset: 0.
			self br: skipB].
	blk := skipB
!
emitCoroutineHelpers
	"samaltak_to_vm() -> void"
	self beginFunction: 'samaltak_to_vm' returnType: #void paramTypes: #() isStatic: true.
	[
		self storeGlobal: 'samaltak_on_vm' val: (self constInt: 1 type: #u8).
		self call: 'samaltak_switch' ret: #void
			args: {self globalAddr: 'samaltak_main_sp'. self loadGlobal: 'samaltak_vm_sp' type: #ptr}
			types: #(#ptr #ptr).
		self retVoid
	] value.

	"samaltak_to_main(i32 ms) -> void"
	self beginFunction: 'samaltak_to_main' returnType: #void paramTypes: #(#i32) isStatic: true.
	[
		self storeGlobal: 'samaltak_request_ms' val: (self param: 1).
		self storeGlobal: 'samaltak_on_vm' val: (self constInt: 0 type: #u8).
		self call: 'samaltak_switch' ret: #void
			args: {self globalAddr: 'samaltak_vm_sp'. self loadGlobal: 'samaltak_main_sp' type: #ptr}
			types: #(#ptr #ptr).
		self retVoid
	] value.

	"samaltak_vm_start() -> void"
	self beginFunction: 'samaltak_vm_start' returnType: #void paramTypes: #() isStatic: true.
	[
		self callInd: (self loadGlobal: 'samaltak_entry' type: #ptr) ret: #void args: #() types: #().
		self storeGlobal: 'samaltak_vm_done' val: (self constInt: 1 type: #u8).
		self call: 'samaltak_to_main' ret: #void args: {self constInt: 0 type: #i32} types: #(#i32).
		self retVoid
	] value.

	"samaltak_live(SDL_Window *sw) -> void"
	self beginFunction: 'samaltak_live' returnType: #void paramTypes: #(#ptr) isStatic: true.
	[
		| sw end wA hA retB loopB delayChkB delayB w h req |
		sw := self param: 1.
		retB := fn newBlock: 'lv_ret'.
		self cbr: (self isNull: sw) true: retB false: (fn newBlock: 'lv_sz').
		blk := fn blocks last.
		end := self emit: #add type: #u64 operands: {self call: 'SDL_GetTicksNS' ret: #u64 args: #() types: #(). self constInt: 50000000 type: #u64} aux: nil.
		wA := self alloca: 'lw' size: 4.
		hA := self alloca: 'lh' size: 4.
		self cbr: (self isZero: (self call: 'SDL_GetWindowSize' ret: #u8 args: {sw. wA. hA} types: #(#ptr #ptr #ptr))) true: retB false: (fn newBlock: 'lv_start').
		blk := fn blocks last.
		w := self load: wA type: #i32 offset: 0.
		h := self load: hA type: #i32 offset: 0.
		loopB := fn newBlock: 'lv_loop'.
		delayChkB := fn newBlock: 'lv_dchk'.
		delayB := fn newBlock: 'lv_delay'.
		self br: loopB.
		blk := loopB.
		self call: 'samaltak_to_vm' ret: #void args: #() types: #().
		self cbr: (self isNonZero: (self loadGlobal: 'samaltak_vm_done' type: #u8)) true: retB false: (fn newBlock: 'lv_c1').
		blk := fn blocks last.
		self cbr: (self emit: #and type: #bool operands: {
			self icmp: #eq a: (self loadGlobal: 'samaltak_shown_sw' type: #ptr) b: sw.
			self emit: #and type: #bool operands: {
				self icmp: #eq a: (self loadGlobal: 'samaltak_shown_w' type: #i32) b: w.
				self icmp: #eq a: (self loadGlobal: 'samaltak_shown_h' type: #i32) b: h} aux: nil} aux: nil)
			true: retB false: (fn newBlock: 'lv_c2').
		blk := fn blocks last.
		self cbr: (self icmp: #ugt a: (self call: 'SDL_GetTicksNS' ret: #u64 args: #() types: #()) b: end) true: retB false: delayChkB.
		blk := delayChkB.
		req := self loadGlobal: 'samaltak_request_ms' type: #i32.
		self cbr: (self emit: #and type: #bool operands: {self icmp: #ne a: req b: (self constInt: -2 type: #i32). self icmp: #ne a: req b: (self constInt: 0 type: #i32)} aux: nil)
			true: delayB false: loopB.
		blk := delayB.
		self call: 'SDL_DelayNS' ret: #void args: {self constInt: 500000 type: #u64} types: #(#u64).
		self br: loopB.
		blk := retB.
		self retVoid
	] value.

	"samaltak_did_resize(id listener, SEL selector, id note) -> void"
	self beginFunction: 'samaltak_did_resize' returnType: #void paramTypes: #(#ptr #ptr #ptr) isStatic: true.
	[
		| origImp doneB obj sw |
		origImp := self loadGlobal: 'samaltak_listener_did_resize' type: #ptr.
		self callInd: origImp ret: #void args: {self param: 1. self param: 2. self param: 3} types: #(#ptr #ptr #ptr).
		doneB := fn newBlock: 'dr_done'.
		self cbr: (self isNonZero: (self loadGlobal: 'samaltak_on_vm' type: #u8)) true: doneB false: (fn newBlock: 'dr_go').
		blk := fn blocks last.
		obj := self msgPtr: (self param: 3) sel: 'object'.
		sw := self call: 'samaltak_sdl_window' ret: #ptr args: {obj} types: #(#ptr).
		self call: 'samaltak_live' ret: #void args: {sw} types: #(#ptr).
		self br: doneB.
		blk := doneB.
		self retVoid
	] value.

	"samaltak_live_tick(void *unused, SDL_Event *e) -> bool"
	self beginFunction: 'samaltak_live_tick' returnType: #bool paramTypes: #(#ptr #ptr) isStatic: true.
	[
		| ev retTrue ty data1 end loopB |
		ev := self param: 2.
		retTrue := fn newBlock: 'lt_ret'.
		ty := self load: ev type: #u32 offset: 0.
		self cbr: (self icmp: #ne a: ty b: (self constInt: 16r204 type: #u32)) true: retTrue false: (fn newBlock: 'lt_c1').
		blk := fn blocks last.
		data1 := self load: ev type: #i32 offset: 20.
		self cbr: (self icmp: #ne a: data1 b: (self constInt: 1 type: #i32)) true: retTrue false: (fn newBlock: 'lt_c2').
		blk := fn blocks last.
		self cbr: (self isNonZero: (self loadGlobal: 'samaltak_on_vm' type: #u8)) true: retTrue false: (fn newBlock: 'lt_c3').
		blk := fn blocks last.
		self cbr: (self isNonZero: (self loadGlobal: 'samaltak_vm_done' type: #u8)) true: retTrue false: (fn newBlock: 'lt_go').
		blk := fn blocks last.
		end := self emit: #add type: #u64 operands: {self call: 'SDL_GetTicksNS' ret: #u64 args: #() types: #(). self constInt: 8000000 type: #u64} aux: nil.
		loopB := fn newBlock: 'lt_loop'.
		self br: loopB.
		blk := loopB.
		self call: 'samaltak_to_vm' ret: #void args: #() types: #().
		self cbr: (self emit: #and type: #bool operands: {
			self isZero: (self loadGlobal: 'samaltak_vm_done' type: #u8).
			self emit: #and type: #bool operands: {
				self icmp: #eq a: (self loadGlobal: 'samaltak_request_ms' type: #i32) b: (self constInt: -2 type: #i32).
				self icmp: #ult a: (self call: 'SDL_GetTicksNS' ret: #u64 args: #() types: #()) b: end} aux: nil} aux: nil)
			true: loopB false: retTrue.
		blk := retTrue.
		self ret: (self constInt: 1 type: #bool)
	] value
!
emitPublicEntryPointsA
	"1. double samaltak_wheel_point_scale(void)"
	self beginFunction: 'samaltak_wheel_point_scale' returnType: #f64 paramTypes: #() isStatic: false.
	self ret: (self loadGlobal: 'samaltak_wheel_scale' type: #f64).

	"2. void samaltak_submitted(void)"
	self beginFunction: 'samaltak_submitted' returnType: #void paramTypes: #() isStatic: false.
	[
		| fsw doneB |
		fsw := self loadGlobal: 'samaltak_frame_sw' type: #ptr.
		doneB := fn newBlock: 'sub_done'.
		self cbr: (self isNull: fsw) true: doneB false: (fn newBlock: 'sub_go').
		blk := fn blocks last.
		self storeGlobal: 'samaltak_shown_sw' val: fsw.
		self storeGlobal: 'samaltak_shown_w' val: (self loadGlobal: 'samaltak_frame_w' type: #i32).
		self storeGlobal: 'samaltak_shown_h' val: (self loadGlobal: 'samaltak_frame_h' type: #i32).
		self storeGlobal: 'samaltak_frame_sw' val: (self constInt: 0 type: #ptr).
		self br: doneB.
		blk := doneB.
		self retVoid
	] value.

	"3. bool samaltak_sizes(SDL_Window *sw)"
	self beginFunction: 'samaltak_sizes' returnType: #bool paramTypes: #(#ptr) isStatic: false.
	[
		| c1 c2 |
		c1 := self isNotNull: (self loadGlobal: 'samaltak_resizing' type: #ptr).
		c2 := self icmp: #eq a: (self param: 1) b: (self loadGlobal: 'samaltak_resizing_sdl' type: #ptr).
		self ret: (self emit: #and type: #bool operands: {c1. c2} aux: nil)
	] value.

	"4. void samaltak_pump(void)"
	self beginFunction: 'samaltak_pump' returnType: #void paramTypes: #() isStatic: false.
	[
		| vmB mainB doneB |
		vmB := fn newBlock: 'p_vm'. mainB := fn newBlock: 'p_main'. doneB := fn newBlock: 'p_done'.
		self cbr: (self isNonZero: (self loadGlobal: 'samaltak_on_vm' type: #u8)) true: vmB false: mainB.
		blk := vmB.
		self call: 'samaltak_to_main' ret: #void args: {self constInt: -2 type: #i32} types: #(#i32).
		self br: doneB.
		blk := mainB.
		self call: 'SDL_PumpEvents' ret: #void args: #() types: #().
		self br: doneB.
		blk := doneB.
		self retVoid
	] value.

	"5. void samaltak_wait(int ms)"
	self beginFunction: 'samaltak_wait' returnType: #void paramTypes: #(#i32) isStatic: false.
	[
		| vmB mainB doneB |
		vmB := fn newBlock: 'w_vm'. mainB := fn newBlock: 'w_main'. doneB := fn newBlock: 'w_done'.
		self cbr: (self isNonZero: (self loadGlobal: 'samaltak_on_vm' type: #u8)) true: vmB false: mainB.
		blk := vmB.
		self call: 'samaltak_to_main' ret: #void args: {self param: 1} types: #(#i32).
		self br: doneB.
		blk := mainB.
		self call: 'SDL_WaitEventTimeout' ret: #u8 args: {self constInt: 0 type: #ptr. self param: 1} types: #(#ptr #i32).
		self br: doneB.
		blk := doneB.
		self retVoid
	] value.

	"6. void samaltak_run(void (*entry)(void))"
	self beginFunction: 'samaltak_run' returnType: #void paramTypes: #(#ptr) isStatic: false.
	[
		| entry stackSize listener method fallbackB mapB setupB base frame watchA loopB addWatchB dispatchB pumpB waitB doneB req |
		entry := self param: 1.
		stackSize := 64 bitShift: 20.
		listener := self objcClass: 'SDL3Cocoa_WindowListener'.
		fallbackB := fn newBlock: 'run_fb'.
		mapB := fn newBlock: 'run_map'.
		setupB := fn newBlock: 'run_setup'.
		doneB := fn newBlock: 'run_done'.
		self cbr: (self isNull: listener) true: fallbackB false: (fn newBlock: 'run_meth').
		blk := fn blocks last.
		method := self call: 'class_getInstanceMethod' ret: #ptr args: {listener. self sel: 'windowDidResize:'} types: #(#ptr #ptr).
		self cbr: (self isNull: method) true: fallbackB false: mapB.
		blk := mapB.
		base := self call: 'mmap' ret: #ptr
			args: {self constInt: 0 type: #ptr. self constInt: stackSize type: #u64. self constInt: 3 type: #i32.
				self constInt: 16r1002 type: #i32. self constInt: -1 type: #i32. self constInt: 0 type: #i64}
			types: #(#ptr #u64 #i32 #i32 #i32 #i64).
		self cbr: (self icmp: #eq a: base b: (self constInt: -1 type: #ptr)) true: fallbackB false: setupB.
		blk := fallbackB.
		self callInd: entry ret: #void args: #() types: #().
		self br: doneB.
		blk := setupB.
		self call: 'mprotect' ret: #i32 args: {base. self constInt: 65536 type: #u64. self constInt: 0 type: #i32} types: #(#ptr #u64 #i32).
		frame := self emit: #add type: #ptr operands: {base. self constInt: stackSize - 160 type: #i64} aux: nil.
		self call: 'memset' ret: #ptr args: {frame. self constInt: 0 type: #i32. self constInt: 160 type: #u64} types: #(#ptr #i32 #u64).
		"frame[11] = x30 at offset 88"
		self store: frame val: (self funcAddr: 'samaltak_vm_start') offset: 88.
		self storeGlobal: 'samaltak_entry' val: entry.
		self storeGlobal: 'samaltak_vm_sp' val: frame.
		self storeGlobal: 'samaltak_listener_did_resize' val: (self call: 'method_setImplementation' ret: #ptr
			args: {method. self funcAddr: 'samaltak_did_resize'} types: #(#ptr #ptr)).
		watchA := self alloca: 'watching' size: 1.
		self store: watchA val: (self constInt: 0 type: #u8) offset: 0.
		loopB := fn newBlock: 'run_loop'.
		addWatchB := fn newBlock: 'run_addw'.
		dispatchB := fn newBlock: 'run_disp'.
		pumpB := fn newBlock: 'run_pump'.
		waitB := fn newBlock: 'run_wait'.
		self br: loopB.
		blk := loopB.
		self call: 'samaltak_to_vm' ret: #void args: #() types: #().
		self cbr: (self isNonZero: (self loadGlobal: 'samaltak_vm_done' type: #u8)) true: doneB false: (fn newBlock: 'run_wchk').
		blk := fn blocks last.
		self cbr: (self isZero: (self load: watchA type: #u8 offset: 0)) true: addWatchB false: dispatchB.
		blk := addWatchB.
		self store: watchA val: (self call: 'SDL_AddEventWatch' ret: #u8
			args: {self funcAddr: 'samaltak_live_tick'. self constInt: 0 type: #ptr} types: #(#ptr #ptr)) offset: 0.
		self br: dispatchB.
		blk := dispatchB.
		req := self loadGlobal: 'samaltak_request_ms' type: #i32.
		self cbr: (self icmp: #eq a: req b: (self constInt: -2 type: #i32)) true: pumpB false: waitB.
		blk := pumpB.
		self call: 'SDL_PumpEvents' ret: #void args: #() types: #().
		self br: loopB.
		blk := waitB.
		self call: 'SDL_WaitEventTimeout' ret: #u8 args: {self constInt: 0 type: #ptr. req} types: #(#ptr #i32).
		self br: loopB.
		blk := doneB.
		self retVoid
	] value
!
emitPublicEntryPointsB
	"7. void samaltak_install_paste(void)"
	self beginFunction: 'samaltak_install_paste' returnType: #void paramTypes: #() isStatic: false.
	[
		| doneB app method |
		doneB := fn newBlock: 'ip_done'.
		self cbr: (self isNonZero: (self loadGlobal: 'samaltak_paste_installed' type: #u8)) true: doneB false: (fn newBlock: 'ip_go').
		blk := fn blocks last.
		app := self objcClass: 'SDL3Application'.
		self cbr: (self isNull: app) true: doneB false: (fn newBlock: 'ip_meth').
		blk := fn blocks last.
		method := self call: 'class_getInstanceMethod' ret: #ptr args: {app. self sel: 'sendEvent:'} types: #(#ptr #ptr).
		self cbr: (self isNull: method) true: doneB false: (fn newBlock: 'ip_set').
		blk := fn blocks last.
		self storeGlobal: 'samaltak_application_send_event' val: (self call: 'method_setImplementation' ret: #ptr
			args: {method. self funcAddr: 'samaltak_send_event'} types: #(#ptr #ptr)).
		self storeGlobal: 'samaltak_paste_installed' val: (self constInt: 1 type: #u8).
		self br: doneB.
		blk := doneB.
		self retVoid
	] value.

	"8. void samaltak_desktop_configure(SDL_Window *sw, bool passThrough)"
	self beginFunction: 'samaltak_desktop_configure' returnType: #void paramTypes: #(#ptr #bool) isStatic: false.
	[
		| win app prevents doneB ptB rcB afterPtB |
		win := self call: 'samaltak_ns_window' ret: #ptr args: {self param: 1} types: #(#ptr).
		doneB := fn newBlock: 'dc_done'.
		self cbr: (self isNull: win) true: doneB false: (fn newBlock: 'dc_go').
		blk := fn blocks last.
		app := self msgPtr: (self objcClass: 'NSApplication') sel: 'sharedApplication'.
		prevents := self sel: '_setPreventsActivation:'.
		self msgVoid: win sel: 'setLevel:' argI64: (self call: 'samaltak_desktop_level' ret: #i64 args: #() types: #()).
		self msgVoid: win sel: 'setCollectionBehavior:' argU64: (self constInt: (1 bitOr: (16 bitOr: 64)) type: #u64).
		self msgVoid: win sel: 'setHasShadow:' argU8: (self constInt: 0 type: #u8).
		ptB := fn newBlock: 'dc_pt'. rcB := fn newBlock: 'dc_rc'. afterPtB := fn newBlock: 'dc_after'.
		self cbr: (self param: 2) true: ptB false: rcB.
		blk := ptB.
		self call: 'samaltak_pass_through' ret: #void args: {win} types: #(#ptr).
		self br: afterPtB.
		blk := rcB.
		self call: 'samaltak_round_corners' ret: #void args: {win} types: #(#ptr).
		self br: afterPtB.
		blk := afterPtB.
		self call: 'objc_msgSend' ret: #u8 args: {app. self sel: 'setActivationPolicy:'. self constInt: 1 type: #i64} types: #(#ptr #ptr #i64).
		self cbr: (self isNonZero: (self msgU8: win sel: 'respondsToSelector:' argPtr: prevents)) true: (fn newBlock: 'dc_prev') false: doneB.
		blk := fn blocks last.
		self call: 'objc_msgSend' ret: #void args: {win. prevents. self constInt: 1 type: #u8} types: #(#ptr #ptr #u8).
		self br: doneB.
		blk := doneB.
		self retVoid
	] value.

	"9. bool samaltak_is_desktop(SDL_Window *sw)"
	self beginFunction: 'samaltak_is_desktop' returnType: #bool paramTypes: #(#ptr) isStatic: false.
	[
		| win retFalse |
		win := self call: 'samaltak_ns_window' ret: #ptr args: {self param: 1} types: #(#ptr).
		retFalse := fn newBlock: 'id_false'.
		self cbr: (self isNull: win) true: retFalse false: (fn newBlock: 'id_chk').
		blk := fn blocks last.
		self ret: (self icmp: #eq a: (self msgI64: win sel: 'level') b: (self call: 'samaltak_desktop_level' ret: #i64 args: #() types: #())).
		blk := retFalse.
		self ret: (self constInt: 0 type: #bool)
	] value.

	"10. void samaltak_order_front(SDL_Window *sw)"
	self beginFunction: 'samaltak_order_front' returnType: #void paramTypes: #(#ptr) isStatic: false.
	[
		| win doneB |
		win := self call: 'samaltak_ns_window' ret: #ptr args: {self param: 1} types: #(#ptr).
		doneB := fn newBlock: 'of_done'.
		self cbr: (self isNull: win) true: doneB false: (fn newBlock: 'of_go').
		blk := fn blocks last.
		self msgVoid: win sel: 'orderFrontRegardless'.
		self br: doneB.
		blk := doneB.
		self retVoid
	] value.

	"11. int samaltak_corner_radius(SDL_Window *sw)"
	self beginFunction: 'samaltak_corner_radius' returnType: #i32 paramTypes: #(#ptr) isStatic: false.
	[
		| win ret0 view layer r |
		win := self call: 'samaltak_ns_window' ret: #ptr args: {self param: 1} types: #(#ptr).
		ret0 := fn newBlock: 'cr0'.
		self cbr: (self isNull: win) true: ret0 false: (fn newBlock: 'cr_v').
		blk := fn blocks last.
		view := self msgPtr: win sel: 'contentView'.
		self cbr: (self isNull: view) true: ret0 false: (fn newBlock: 'cr_l').
		blk := fn blocks last.
		layer := self msgPtr: view sel: 'layer'.
		self cbr: (self isNull: layer) true: ret0 false: (fn newBlock: 'cr_r').
		blk := fn blocks last.
		r := self msgF64: layer sel: 'cornerRadius'.
		self ret: (self emit: #fptosi type: #i32 operands: {r} aux: nil).
		blk := ret0.
		self ret: (self constInt: 0 type: #i32)
	] value
!
emitPublicEntryPointsC
	"12. bool samaltak_background(SDL_Window *sw, unsigned rgb)"
	self beginFunction: 'samaltak_background' returnType: #bool paramTypes: #(#ptr #u32) isStatic: false.
	[
		| sw rgb win retFalse r g b inv255 nsColB afterNsB cgCol views n iA loopCond loopBody setLayerB nextB doneB iVal sub layer |
		sw := self param: 1. rgb := self param: 2.
		win := self call: 'samaltak_ns_window' ret: #ptr args: {sw} types: #(#ptr).
		retFalse := fn newBlock: 'bg_false'.
		self cbr: (self isNull: win) true: retFalse false: (fn newBlock: 'bg_go').
		blk := fn blocks last.
		inv255 := self constFloat: 255.0.
		r := self emit: #fdiv type: #f64 operands: {self emit: #uitofp type: #f64 operands: {self emit: #and type: #u32 operands: {self emit: #lshr type: #u32 operands: {rgb. self constInt: 16 type: #u32} aux: nil. self constInt: 255 type: #u32} aux: nil} aux: nil. inv255} aux: nil.
		g := self emit: #fdiv type: #f64 operands: {self emit: #uitofp type: #f64 operands: {self emit: #and type: #u32 operands: {self emit: #lshr type: #u32 operands: {rgb. self constInt: 8 type: #u32} aux: nil. self constInt: 255 type: #u32} aux: nil} aux: nil. inv255} aux: nil.
		b := self emit: #fdiv type: #f64 operands: {self emit: #uitofp type: #f64 operands: {self emit: #and type: #u32 operands: {rgb. self constInt: 255 type: #u32} aux: nil} aux: nil. inv255} aux: nil.
		nsColB := fn newBlock: 'bg_nscol'.
		afterNsB := fn newBlock: 'bg_afterNs'.
		self cbr: (self call: 'samaltak_is_desktop' ret: #bool args: {sw} types: #(#ptr)) true: afterNsB false: nsColB.
		blk := nsColB.
		self msgVoid: win sel: 'setBackgroundColor:' argPtr: (self call: 'objc_msgSend' ret: #ptr
			args: {self objcClass: 'NSColor'. self sel: 'colorWithSRGBRed:green:blue:alpha:'. r. g. b. self constFloat: 1.0}
			types: #(#ptr #ptr #f64 #f64 #f64 #f64)).
		self br: afterNsB.
		blk := afterNsB.
		cgCol := self call: 'CGColorCreateSRGB' ret: #ptr args: {r. g. b. self constFloat: 1.0} types: #(#f64 #f64 #f64 #f64).
		views := self msgPtr: (self msgPtr: win sel: 'contentView') sel: 'subviews'.
		n := self msgU64: views sel: 'count'.
		iA := self alloca: 'i' size: 8.
		self store: iA val: (self constInt: 0 type: #u64) offset: 0.
		loopCond := fn newBlock: 'bg_cond'. loopBody := fn newBlock: 'bg_body'.
		setLayerB := fn newBlock: 'bg_set'. nextB := fn newBlock: 'bg_next'. doneB := fn newBlock: 'bg_done'.
		self br: loopCond.
		blk := loopCond.
		iVal := self load: iA type: #u64 offset: 0.
		self cbr: (self icmp: #ult a: iVal b: n) true: loopBody false: doneB.
		blk := loopBody.
		sub := self msgPtr: views sel: 'objectAtIndex:' argU64: iVal.
		layer := self msgPtr: sub sel: 'layer'.
		self cbr: (self isNotNull: layer) true: setLayerB false: nextB.
		blk := setLayerB.
		self msgVoid: layer sel: 'setBackgroundColor:' argPtr: cgCol.
		self br: nextB.
		blk := nextB.
		self store: iA val: (self emit: #add type: #u64 operands: {iVal. self constInt: 1 type: #u64} aux: nil) offset: 0.
		self br: loopCond.
		blk := doneB.
		self call: 'CGColorRelease' ret: #void args: {cgCol} types: #(#ptr).
		self ret: (self constInt: 1 type: #bool).
		blk := retFalse.
		self ret: (self constInt: 0 type: #bool)
	] value.

	"13. void samaltak_presenting(SDL_Window *sw, int w, int h)"
	self beginFunction: 'samaltak_presenting' returnType: #void paramTypes: #(#ptr #i32 #i32) isStatic: false.
	[
		| sw w h wd hd res doneB cvA cw ch applyB relChkB endB |
		sw := self param: 1. w := self param: 2. h := self param: 3.
		self storeGlobal: 'samaltak_frame_sw' val: sw.
		self storeGlobal: 'samaltak_frame_w' val: w.
		self storeGlobal: 'samaltak_frame_h' val: h.
		res := self loadGlobal: 'samaltak_resizing' type: #ptr.
		doneB := fn newBlock: 'pr_done'.
		self cbr: (self emit: #or type: #bool operands: {self isNull: res. self icmp: #ne a: sw b: (self loadGlobal: 'samaltak_resizing_sdl' type: #ptr)} aux: nil)
			true: doneB false: (fn newBlock: 'pr_go').
		blk := fn blocks last.
		wd := self emit: #sitofp type: #f64 operands: {w} aux: nil.
		hd := self emit: #sitofp type: #f64 operands: {h} aux: nil.
		cvA := self alloca: 'pcvf' size: 32.
		self call: 'samaltak_objc_rect' ret: #void args: {self msgPtr: res sel: 'contentView'. self sel: 'frame'. cvA} types: #(#ptr #ptr #ptr).
		cw := self load: cvA type: #f64 offset: 16.
		ch := self load: cvA type: #f64 offset: 24.
		applyB := fn newBlock: 'pr_apply'.
		relChkB := fn newBlock: 'pr_relchk'.
		endB := fn newBlock: 'pr_end'.
		self cbr: (self emit: #and type: #bool operands: {self fcmp: #eq a: cw b: wd. self fcmp: #eq a: ch b: hd} aux: nil)
			true: relChkB false: applyB.
		blk := applyB.
		self call: 'samaltak_resize_apply' ret: #void args: {wd. hd} types: #(#f64 #f64).
		self call: 'samaltak_await_server' ret: #void args: {res} types: #(#ptr).
		self br: relChkB.
		blk := relChkB.
		self cbr: (self emit: #and type: #bool operands: {
			self isNonZero: (self loadGlobal: 'samaltak_resize_released' type: #u8).
			self emit: #and type: #bool operands: {
				self fcmp: #eq a: wd b: (self loadGlobal: 'samaltak_resize_sent' type: #f64 offset: 0).
				self fcmp: #eq a: hd b: (self loadGlobal: 'samaltak_resize_sent' type: #f64 offset: 8)} aux: nil} aux: nil)
			true: endB false: doneB.
		blk := endB.
		self call: 'samaltak_resize_end' ret: #void args: #() types: #().
		self br: doneB.
		blk := doneB.
		self retVoid
	] value.

	"14. bool samaltak_resize_request_of(SDL_Window **sw, int *w, int *h)"
	self beginFunction: 'samaltak_resize_request_of' returnType: #bool paramTypes: #(#ptr #ptr #ptr) isStatic: false.
	[
		| res retFalse cvA cw ch reqW reqH sentW sentH sendB relChkB applyChkB applyB endB eqCur elapsed |
		res := self loadGlobal: 'samaltak_resizing' type: #ptr.
		retFalse := fn newBlock: 'rro_false'.
		self cbr: (self isNull: res) true: retFalse false: (fn newBlock: 'rro_go').
		blk := fn blocks last.
		cvA := self alloca: 'rcvf' size: 32.
		self call: 'samaltak_objc_rect' ret: #void args: {self msgPtr: res sel: 'contentView'. self sel: 'frame'. cvA} types: #(#ptr #ptr #ptr).
		cw := self load: cvA type: #f64 offset: 16.
		ch := self load: cvA type: #f64 offset: 24.
		reqW := self loadGlobal: 'samaltak_resize_requested' type: #f64 offset: 0.
		reqH := self loadGlobal: 'samaltak_resize_requested' type: #f64 offset: 8.
		sentW := self loadGlobal: 'samaltak_resize_sent' type: #f64 offset: 0.
		sentH := self loadGlobal: 'samaltak_resize_sent' type: #f64 offset: 8.
		sendB := fn newBlock: 'rro_send'.
		relChkB := fn newBlock: 'rro_relchk'.
		applyChkB := fn newBlock: 'rro_appchk'.
		applyB := fn newBlock: 'rro_apply'.
		endB := fn newBlock: 'rro_end'.
		self cbr: (self emit: #and type: #bool operands: {self fcmp: #eq a: reqW b: sentW. self fcmp: #eq a: reqH b: sentH} aux: nil)
			true: relChkB false: sendB.
		blk := sendB.
		self storeGlobal: 'samaltak_resize_sent' val: reqW offset: 0.
		self storeGlobal: 'samaltak_resize_sent' val: reqH offset: 8.
		self store: (self param: 1) val: (self loadGlobal: 'samaltak_resizing_sdl' type: #ptr) offset: 0.
		self store: (self param: 2) val: (self emit: #fptosi type: #i32 operands: {reqW} aux: nil) offset: 0.
		self store: (self param: 3) val: (self emit: #fptosi type: #i32 operands: {reqH} aux: nil) offset: 0.
		self ret: (self constInt: 1 type: #bool).
		blk := relChkB.
		self cbr: (self isNonZero: (self loadGlobal: 'samaltak_resize_released' type: #u8)) true: applyChkB false: retFalse.
		blk := applyChkB.
		eqCur := self emit: #and type: #bool operands: {self fcmp: #eq a: cw b: sentW. self fcmp: #eq a: ch b: sentH} aux: nil.
		elapsed := self emit: #sub type: #u64 operands: {self call: 'SDL_GetTicks' ret: #u64 args: #() types: #(). self loadGlobal: 'samaltak_resize_released_at' type: #u64} aux: nil.
		self cbr: (self emit: #or type: #bool operands: {eqCur. self icmp: #ugt a: elapsed b: (self constInt: 1000 type: #u64)} aux: nil)
			true: (fn newBlock: 'rro_fin') false: retFalse.
		blk := fn blocks last.
		self cbr: eqCur true: endB false: applyB.
		blk := applyB.
		self call: 'samaltak_resize_apply' ret: #void args: {sentW. sentH} types: #(#f64 #f64).
		self br: endB.
		blk := endB.
		self call: 'samaltak_resize_end' ret: #void args: #() types: #().
		self br: retFalse.
		blk := retFalse.
		self ret: (self constInt: 0 type: #bool)
	] value
! !
