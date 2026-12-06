Object subclass: #LowtalkCompiler
	instanceVariableNames: 'abi includeTestExports optimize timing profileMetaPath profileDefaultRawPath profileData'
	classVariableNames: ''
	package: 'VM-LowtalkCompiler'!

LowtalkCompiler comment: 'I compile Lowtalk VMModules directly from Smalltalk to native object files (.o: ARM64 Mach-O on Darwin, x86-64 ELF on Linux) and link standalone executables via ld, with native profile-guided optimization (PGO), without generating C or invoking a C compiler.'!

!LowtalkCompiler class methodsFor: 'compiling'!
compileModules: moduleClasses toObjectFile: objPath
	^self new compileModules: moduleClasses toObjectFile: objPath
!
compileModules: moduleClasses toExecutable: exePath extraLibs: libs
	^self new compileModules: moduleClasses toExecutable: exePath extraLibs: libs
!
buildHeadlessVMTo: exePath
	^self new buildHeadlessVMTo: exePath
!
buildHeadlessVMTo: exePath profile: profilePath
	^(self new profileUse: profilePath) buildHeadlessVMTo: exePath
!
buildHeadlessVMForProfileGenTo: exePath metaFile: metaPath defaultRaw: rawPath
	^(self new profileGenerateMeta: metaPath defaultRaw: rawPath) buildHeadlessVMTo: exePath
!
buildPlatformVMTo: exePath
	^self new buildPlatformVMTo: exePath
!
buildPlatformVMTo: exePath profile: profilePath
	^(self new profileUse: profilePath) buildPlatformVMTo: exePath
!
buildPlatformVMForProfileGenTo: exePath metaFile: metaPath defaultRaw: rawPath
	^(self new profileGenerateMeta: metaPath defaultRaw: rawPath) buildPlatformVMTo: exePath
!
headlessModules
	^self headlessModulesFor: self hostABI
!
platformModules
	^self platformModulesFor: self hostABI
!
headlessModulesFor: anABI
	^(self vmModulesFor: anABI) reject: [:m | m packageName = 'VM-Platform']
!
platformModulesFor: anABI
	^(self vmModulesFor: anABI) reject: [:m | m name = 'HeadlessPlatform']
!
vmModulesFor: anABI
	^VMTranslator vmModules reject: [:m |
		(m targetOS notNil and: [m targetOS ~~ anABI os]) or: [
			m targetArch notNil and: [m targetArch ~~ anABI arch]]]
! !

!LowtalkCompiler class methodsFor: 'host'!
hostABI
	"The ABI of the machine I run on: x86-64 Linux, else ARM64 Darwin."
	| proc |
	proc := OSProcess run: 'uname -sm'.
	^(proc succeeded and: [proc output trimBoth = 'Linux x86_64'])
		ifTrue: [LTCPlatformABI linuxX86_64]
		ifFalse: [LTCPlatformABI darwinArm64]
! !

!LowtalkCompiler methodsFor: 'initialization'!
initialize
	abi := self class hostABI.
	includeTestExports := false.
	optimize := true.
	timing := Dictionary new
!
abi: anABI
	abi := anABI
!
includeTestExports: aBoolean
	includeTestExports := aBoolean
!
optimize: aBoolean
	optimize := aBoolean
!
profileGenerateMeta: metaPath defaultRaw: rawPath
	profileMetaPath := metaPath.
	profileDefaultRawPath := rawPath.
	profileData := nil
!
profileData: anLTCProfileData
	profileData := anLTCProfileData.
	profileMetaPath := nil.
	profileDefaultRawPath := nil
!
profileUse: profilePath
	self profileData: (LTCProfileData readFromFile: profilePath)
!
timing
	^timing
!
headlessModules
	^self class headlessModulesFor: abi
!
platformModules
	^self class platformModulesFor: abi
! !

!LowtalkCompiler methodsFor: 'compiling'!
hotnessOfFunction: fn
	| best |
	best := profileData notNil ifTrue: [profileData entryCountFor: fn name] ifFalse: [0].
	fn blocks do: [:b |
		| c |
		c := b execCount.
		(c notNil and: [c > best]) ifTrue: [best := c]].
	^best
!
compileModules: moduleClasses toObjectFile: objPath
	| t0 t1 t2 t3 t4 t5 t6 tr cFns mod orderedFns encodedFuncs extraFuncs size |
	t0 := Time millisecondClockValue.
	tr := (VMTranslator modules: moduleClasses header: 'samaltak') setArch: abi arch; yourself.
	cFns := tr translateToCFunctions.
	t1 := Time millisecondClockValue.
	mod := (LTCBuilder translator: tr abi: abi)
		includeTestExports: includeTestExports;
		buildModuleFromFunctions: cFns.
	(abi isDarwin and: [mod externSymbols includes: 'samaltak_run']) ifTrue: [
		LTCDarwinPlatformEmitter emitIntoModule: mod].
	t2 := Time millisecondClockValue.
	profileMetaPath notNil
		ifTrue: [
			LTCOptimizer optimize: mod profileMeta: profileMetaPath defaultRaw: profileDefaultRawPath]
		ifFalse: [
			profileData notNil ifTrue: [mod profileData: profileData].
			optimize ifTrue: [LTCOptimizer optimize: mod]].
	t3 := Time millisecondClockValue.
	mod functions do: [:fn | self lowerClass lowerFunction: fn module: mod].
	t4 := Time millisecondClockValue.
	mod functions do: [:fn | self regAllocClass allocate: fn machineBlocks].
	t5 := Time millisecondClockValue.
	orderedFns := mod functions asOrderedCollection.
	profileData notNil ifTrue: [
		| hotMap |
		hotMap := IdentityDictionary new: orderedFns size * 2.
		orderedFns do: [:fn | hotMap at: fn put: (self hotnessOfFunction: fn)].
		orderedFns sort: [:a :b | (hotMap at: a) > (hotMap at: b)]].
	encodedFuncs := OrderedCollection new: orderedFns size + 8.
	orderedFns do: [:fn |
		encodedFuncs add: (self encoderClass encodeFunction: fn machineBlocks abi: abi)].
	"Emit built-in helpers required by Lowtalk intrinsics / weak runtime checks / Darwin platform."
	extraFuncs := self buildHelperFunctionsFor: mod.
	encodedFuncs addAll: extraFuncs.
	t6 := Time millisecondClockValue.
	size := self objectWriterClass writeModule: mod functions: encodedFuncs toFile: objPath.
	timing at: #translate put: t1 - t0.
	timing at: #buildIR put: t2 - t1.
	timing at: #optimize put: t3 - t2.
	timing at: #lower put: t4 - t3.
	timing at: #regalloc put: t5 - t4.
	timing at: #encode put: t6 - t5.
	timing at: #writeObj put: Time millisecondClockValue - t6.
	timing at: #total put: Time millisecondClockValue - t0.
	timing at: #objectBytes put: size.
	^size
!
lowerClass
	^abi isX86_64 ifTrue: [LTCAmd64Lower] ifFalse: [LTCArm64Lower]
!
regAllocClass
	^abi isX86_64 ifTrue: [LTCAmd64RegAlloc] ifFalse: [LTCRegAlloc]
!
encoderClass
	^abi isX86_64 ifTrue: [LTCAmd64Encoder] ifFalse: [LTCArm64Encoder]
!
objectWriterClass
	^abi isLinux ifTrue: [LTCElfWriter] ifFalse: [LTCMachOWriter]
!
buildHelperFunctionsFor: mod
	"ARM64 only: the div128 helper and the Darwin helpers."
	| helpers |
	helpers := OrderedCollection new.
	abi isArm64 ifFalse: [^helpers].
	helpers add: LTCArm64Encoder emitDiv128Helper.
	(mod externSymbols includes: 'thread_selfcounts_checked') ifTrue: [
		mod noteWeakExtern: 'thread_selfcounts'.
		helpers add: LTCArm64Encoder emitThreadSelfcountsHelper].
	(mod isDefinedFunction: 'samaltak_run') ifTrue: [
		helpers addAll: LTCDarwinPlatformEmitter encodedHelpers].
	^helpers
!
pkgConfigLdFlags: pkgName fallback: fallbackFlags
	"Convert pkg-config --libs output into direct ld flags (converting -Wl,-rpath,X and -Wl,a,b and adding -rpath for -L dirs)."
	| proc tokens out |
	proc := OSProcess run: 'pkg-config --libs ' , pkgName.
	proc succeeded ifFalse: [^fallbackFlags].
	tokens := proc output trimBoth substrings.
	out := WriteStream on: String new.
	tokens do: [:tok |
		(tok beginsWith: '-Wl,-rpath,')
			ifTrue: [out nextPutAll: '-rpath '; nextPutAll: (tok copyFrom: 12 to: tok size); nextPut: Character space]
			ifFalse: [
				(tok beginsWith: '-Wl,')
					ifTrue: [out nextPutAll: ((tok copyFrom: 5 to: tok size) copyReplaceAll: ',' with: ' '); nextPut: Character space]
					ifFalse: [
						out nextPutAll: tok; nextPut: Character space.
						(tok beginsWith: '-L') ifTrue: [
							out nextPutAll: '-rpath '; nextPutAll: (tok copyFrom: 3 to: tok size); nextPut: Character space]]]].
	^out contents trimBoth
!
linkObjects: objPaths toExecutable: exePath extraFlags: extraFlags
	"Link Mach-O object file(s) directly using xcrun ld (no C compiler)."
	| sdkProc sdkPath verProc osVer sdkVerProc sdkVer cmd proc |
	sdkProc := OSProcess run: 'xcrun --show-sdk-path'.
	sdkProc succeeded ifFalse: [self error: 'xcrun --show-sdk-path failed: ' , sdkProc errorOutput].
	sdkPath := sdkProc output trimBoth.
	verProc := OSProcess run: 'sw_vers -productVersion'.
	osVer := verProc succeeded ifTrue: [verProc output trimBoth] ifFalse: ['15.0.0'].
	sdkVerProc := OSProcess run: 'xcrun --show-sdk-version'.
	sdkVer := sdkVerProc succeeded ifTrue: [sdkVerProc output trimBoth] ifFalse: [osVer].
	cmd := 'xcrun ld -arch arm64 -platform_version macos ' , osVer , ' ' , sdkVer , ' -syslibroot ' , sdkPath , ' -o ' , exePath , ' '.
	objPaths do: [:p | cmd := cmd , p , ' '].
	cmd := cmd , '-lSystem -lm -lpthread ' , extraFlags.
	proc := OSProcess run: cmd.
	proc succeeded ifFalse: [
		self error: 'ld failed (' , proc exitCode printString , '): ' , proc errorOutput , proc output].
	^exePath
!
linkElfObjects: objPaths toExecutable: exePath extraFlags: extraFlags
	"Link ELF object file(s) into a non-PIE glibc executable directly using ld (no C compiler driver)."
	| gccDir cmd proc |
	gccDir := self gccLibDirectory.
	cmd := WriteStream on: String new.
	cmd nextPutAll: 'ld -o '; nextPutAll: exePath; nextPutAll: ' -dynamic-linker /lib64/ld-linux-x86-64.so.2 '.
	cmd nextPutAll: (self crtFile: 'crt1.o'); space; nextPutAll: (self crtFile: 'crti.o'); space; nextPutAll: gccDir; nextPutAll: '/crtbegin.o '.
	objPaths do: [:p | cmd nextPutAll: p; space].
	cmd nextPutAll: '-L'; nextPutAll: gccDir; nextPutAll: ' -L/usr/lib/x86_64-linux-gnu -L/lib/x86_64-linux-gnu '; nextPutAll: extraFlags.
	cmd nextPutAll: ' -lm -lpthread -ldl -lc -lgcc --as-needed -lgcc_s --no-as-needed '.
	cmd nextPutAll: gccDir; nextPutAll: '/crtend.o '; nextPutAll: (self crtFile: 'crtn.o').
	proc := OSProcess run: cmd contents.
	proc succeeded ifFalse: [
		self error: 'ld failed (' , proc exitCode printString , '): ' , proc errorOutput , proc output].
	^exePath
!
crtFile: aName
	"The glibc start file aName (crt1.o, crti.o, crtn.o)."
	#('/usr/lib/x86_64-linux-gnu' '/lib/x86_64-linux-gnu' '/usr/lib64' '/usr/lib') do: [:dir |
		| path |
		path := dir , '/' , aName.
		(File exists: path) ifTrue: [^path]].
	^self error: 'cannot find ' , aName
!
gccLibDirectory
	"The newest /usr/lib/gcc/x86_64-linux-gnu/<version> with crtbegin.o (libgcc, libstdc++)."
	| base versions |
	base := '/usr/lib/gcc/x86_64-linux-gnu'.
	versions := ((File isDirectory: base) ifTrue: [Directory entries: base] ifFalse: [#()])
		select: [:v | File exists: base , '/' , v , '/crtbegin.o'].
	versions isEmpty ifTrue: [^self error: 'cannot find gcc''s crtbegin.o in ' , base].
	^base , '/' , (versions asSortedCollection: [:a :b | (self versionNumber: a) >= (self versionNumber: b)]) first
!
versionNumber: aString
	"12.2.0 -> 12002000, for ordering version directories."
	| parts |
	parts := (aString substrings: '.') , #('0' '0').
	^(parts first: 3) inject: 0 into: [:acc :part | (acc * 1000) + (part asInteger ifNil: [0])]
!
compileModules: moduleClasses toExecutable: exePath extraLibs: extraFlags
	| objPath |
	objPath := exePath , '.o'.
	self compileModules: moduleClasses toObjectFile: objPath.
	abi isLinux ifTrue: [^self linkElfObjects: {objPath} toExecutable: exePath extraFlags: extraFlags].
	^self linkObjects: {objPath} toExecutable: exePath extraFlags: extraFlags
!
buildHeadlessVMTo: exePath
	^self compileModules: self headlessModules toExecutable: exePath extraLibs: ''
!
buildPlatformVMTo: exePath
	| sdlFlags sslFlags flags |
	abi isLinux ifTrue: [
		flags := (#(('sdl3' '-lSDL3') ('openssl' '-lssl -lcrypto') ('shaderc' '-lshaderc_shared') ('wayland-client' '-lwayland-client'))
			collect: [:pair | self pkgConfigLdFlags: pair first fallback: pair last])
				inject: '' into: [:acc :f | acc , f , ' '].
		^self compileModules: self platformModules toExecutable: exePath extraLibs: flags].
	sdlFlags := self pkgConfigLdFlags: 'sdl3' fallback: '-L/opt/homebrew/lib -rpath /opt/homebrew/lib -lSDL3'.
	sslFlags := self pkgConfigLdFlags: 'openssl' fallback: '-L/opt/homebrew/opt/openssl@3/lib -rpath /opt/homebrew/opt/openssl@3/lib -lssl -lcrypto'.
	flags := sdlFlags , ' ' , sslFlags , ' -lobjc -framework Foundation -framework AppKit -framework CoreVideo -framework CoreGraphics'.
	^self compileModules: self platformModules toExecutable: exePath extraLibs: flags
! !
