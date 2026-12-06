Object subclass: #LTCMachOWriter
	instanceVariableNames: 'module encodedFunctions textBytes textRelocs cstringBytes constBytes constRelocs dataBytes dataRelocs bssSize symTable symIndexMap strTable strStream'
	classVariableNames: ''
	package: 'VM-LowtalkCompiler'!

LTCMachOWriter comment: 'I write a relocatable 64-bit Mach-O ARM64 object file (.o) from an LTCModule and its LTCEncodedFunctions.'!

!LTCMachOWriter class methodsFor: 'writing'!
writeModule: anLTCModule functions: encodedFuncs toFile: filePath
	| bytes |
	bytes := self new buildObjectFor: anLTCModule functions: encodedFuncs.
	File writeBytes: bytes to: filePath.
	^bytes size
!
buildBytesForModule: anLTCModule functions: encodedFuncs
	^self new buildObjectFor: anLTCModule functions: encodedFuncs
! !

!LTCMachOWriter methodsFor: 'building'!
buildObjectFor: anLTCModule functions: encodedFuncs
	| abi textAddr cstrAddr constAddr dataAddr bssAddr totalVMSize textOff cstrOff constOff dataOff relocOff textRelOff constRelOff dataRelOff symOff strOff strBytes totalSize out |
	module := anLTCModule.
	abi := module abi.
	encodedFunctions := encodedFuncs.
	symTable := OrderedCollection new.
	symIndexMap := Dictionary new.
	strStream := WriteStream on: (ByteArray new: 4096).
	strStream nextPut: 0. "Mach-O string table begins with a NUL byte."

	"1. Lay out sections in virtual memory (starting at vmaddr 0)."
	self buildTextSection.
	self buildCStringSection.
	self buildDataAndBssSections.
	self buildJumpTablesSection.

	"Compute section virtual addresses (respecting alignments)."
	textAddr := 0.
	cstrAddr := textBytes size.
	constAddr := (cstrAddr + cstringBytes size + 7) bitAnd: -8.
	dataAddr := (constAddr + constBytes size + 15) bitAnd: -16.
	bssAddr := (dataAddr + dataBytes size + 15) bitAnd: -16.
	totalVMSize := bssAddr + bssSize.

	"2. Build symbol table (adjusting each section's symbols by its vmaddr) and resolve all relocations."
	self populateSymbolsTextAddr: textAddr cstrAddr: cstrAddr constAddr: constAddr dataAddr: dataAddr bssAddr: bssAddr.
	self resolveRelocationSymbols: textRelocs.
	self resolveRelocationSymbols: constRelocs.
	self resolveRelocationSymbols: dataRelocs.

	"Pad string table to 8 bytes."
	[strStream position \\ 8 = 0] whileFalse: [strStream nextPut: 0].
	strBytes := strStream contents.

	"3. Compute file offsets."
	"Header (32) + LC_SEGMENT_64 (72 + 5*80 = 472) + LC_BUILD_VERSION (24) + LC_SYMTAB (24) = 552 -> align to 16 = 560."
	textOff := 560.
	cstrOff := textOff + textBytes size.
	constOff := (cstrOff + cstringBytes size + 7) bitAnd: -8.
	dataOff := (constOff + constBytes size + 15) bitAnd: -16.
	relocOff := (dataOff + dataBytes size + 7) bitAnd: -8.
	textRelOff := textRelocs isEmpty ifTrue: [0] ifFalse: [relocOff].
	constRelOff := constRelocs isEmpty ifTrue: [0] ifFalse: [relocOff + (textRelocs size * 8)].
	dataRelOff := dataRelocs isEmpty ifTrue: [0] ifFalse: [relocOff + ((textRelocs size + constRelocs size) * 8)].
	symOff := relocOff + ((textRelocs size + constRelocs size + dataRelocs size) * 8).
	strOff := symOff + (symTable size * 16).
	totalSize := strOff + strBytes size.

	"4. Serialize complete Mach-O object into ByteArray."
	out := ByteArray new: totalSize.
	"mach_header_64 (32 bytes)"
	out uint32At: 1 put: 16rFEEDFACF.  "MH_MAGIC_64"
	out uint32At: 5 put: 16r0100000C.  "CPU_TYPE_ARM64"
	out uint32At: 9 put: 0.            "CPU_SUBTYPE_ARM64_ALL"
	out uint32At: 13 put: 1.           "MH_OBJECT"
	out uint32At: 17 put: 3.           "ncmds"
	out uint32At: 21 put: 520.         "sizeofcmds = 472 + 24 + 24"
	out uint32At: 25 put: 0.           "flags"
	out uint32At: 29 put: 0.           "reserved"

	"LC_SEGMENT_64 at offset 32 (size 472)"
	out uint32At: 33 put: 16r19.       "LC_SEGMENT_64"
	out uint32At: 37 put: 472.         "cmdsize = 72 + 5 * 80"
	"segname (16 zero bytes at 40..55)"
	out uint64At: 57 put: 0.           "vmaddr"
	out uint64At: 65 put: totalVMSize. "vmsize"
	out uint64At: 73 put: textOff.     "fileoff"
	out uint64At: 81 put: (dataOff + dataBytes size) - textOff. "filesize"
	out uint32At: 89 put: 7.           "maxprot"
	out uint32At: 93 put: 7.           "initprot"
	out uint32At: 97 put: 5.           "nsects"
	out uint32At: 101 put: 0.          "flags"

	"Section 1: __TEXT,__text (offset 104)"
	self writeSectionHeaderInto: out at: 104 sect: '__text' seg: '__TEXT' addr: textAddr size: textBytes size fileOff: textOff align: 4 relOff: textRelOff nReloc: textRelocs size flags: 16r80000400.
	"Section 2: __TEXT,__cstring (offset 184)"
	self writeSectionHeaderInto: out at: 184 sect: '__cstring' seg: '__TEXT' addr: cstrAddr size: cstringBytes size fileOff: cstrOff align: 0 relOff: 0 nReloc: 0 flags: 2.
	"Section 3: __DATA,__const (offset 264)"
	self writeSectionHeaderInto: out at: 264 sect: '__const' seg: '__DATA' addr: constAddr size: constBytes size fileOff: constOff align: 3 relOff: constRelOff nReloc: constRelocs size flags: 0.
	"Section 4: __DATA,__data (offset 344)"
	self writeSectionHeaderInto: out at: 344 sect: '__data' seg: '__DATA' addr: dataAddr size: dataBytes size fileOff: dataOff align: 4 relOff: dataRelOff nReloc: dataRelocs size flags: 0.
	"Section 5: __DATA,__bss (offset 424)"
	self writeSectionHeaderInto: out at: 424 sect: '__bss' seg: '__DATA' addr: bssAddr size: bssSize fileOff: 0 align: 4 relOff: 0 nReloc: 0 flags: 1.

	"LC_BUILD_VERSION at offset 504 (size 24)"
	out uint32At: 505 put: 16r32.      "LC_BUILD_VERSION"
	out uint32At: 509 put: 24.         "cmdsize"
	out uint32At: 513 put: 1.          "PLATFORM_MACOS"
	out uint32At: 517 put: 16r000F0000. "minos 15.0.0"
	out uint32At: 521 put: 16r000F0000. "sdk 15.0.0"
	out uint32At: 525 put: 0.          "ntools"

	"LC_SYMTAB at offset 528 (size 24)"
	out uint32At: 529 put: 2.          "LC_SYMTAB"
	out uint32At: 533 put: 24.         "cmdsize"
	out uint32At: 537 put: symOff.     "symoff"
	out uint32At: 541 put: symTable size. "nsyms"
	out uint32At: 545 put: strOff.     "stroff"
	out uint32At: 549 put: strBytes size. "strsize"

	"Copy section contents."
	textBytes size > 0 ifTrue: [out replaceFrom: textOff + 1 to: textOff + textBytes size with: textBytes startingAt: 1].
	cstringBytes size > 0 ifTrue: [out replaceFrom: cstrOff + 1 to: cstrOff + cstringBytes size with: cstringBytes startingAt: 1].
	constBytes size > 0 ifTrue: [out replaceFrom: constOff + 1 to: constOff + constBytes size with: constBytes startingAt: 1].
	dataBytes size > 0 ifTrue: [out replaceFrom: dataOff + 1 to: dataOff + dataBytes size with: dataBytes startingAt: 1].

	"Write relocations."
	self writeRelocs: textRelocs into: out at: textRelOff.
	self writeRelocs: constRelocs into: out at: constRelOff.
	self writeRelocs: dataRelocs into: out at: dataRelOff.

	"Write symbol table."
	symTable doWithIndex: [:sym :i |
		| off |
		off := symOff + ((i - 1) * 16).
		out uint32At: off + 1 put: (sym at: 1). "n_strx"
		out at: off + 5 put: (sym at: 2).       "n_type"
		out at: off + 6 put: (sym at: 3).       "n_sect"
		out uint16At: off + 7 put: (sym at: 4). "n_desc"
		out uint64At: off + 9 put: (sym at: 5)]. "n_value"

	"Write string table."
	out replaceFrom: strOff + 1 to: strOff + strBytes size with: strBytes startingAt: 1.
	^out
! !

!LTCMachOWriter methodsFor: 'building sections'!
buildTextSection
	| totalOff fnOffsets |
	totalOff := 0.
	fnOffsets := Array new: encodedFunctions size.
	encodedFunctions doWithIndex: [:ef :i |
		totalOff := (totalOff + 15) bitAnd: -16.
		fnOffsets at: i put: totalOff.
		totalOff := totalOff + ef codeBytes size].
	textBytes := ByteArray new: totalOff.
	textRelocs := OrderedCollection new.
	encodedFunctions doWithIndex: [:ef :i |
		| base cb |
		base := fnOffsets at: i.
		cb := ef codeBytes.
		cb size > 0 ifTrue: [
			textBytes replaceFrom: base + 1 to: base + cb size with: cb startingAt: 1].
		ef relocations do: [:rel |
			textRelocs add: {base + (rel at: 1). rel at: 2. rel at: 3}]].
	"Stash function offsets in symTable temporarily via a dedicated pass in populateSymbols."
	strTable := fnOffsets
!
buildCStringSection
	| s |
	s := WriteStream on: (ByteArray new: 4096).
	module strings do: [:str |
		1 to: str size do: [:i | s nextPut: ((str at: i) asciiValue bitAnd: 16rFF)].
		s nextPut: 0].
	cstringBytes := s contents
!
buildDataAndBssSections
	| dataOff bssOff dataList abi |
	abi := module abi.
	dataOff := 0.
	bssOff := 0.
	dataList := OrderedCollection new.
	module globals do: [:g |
		| align |
		align := (g alignment max: 8) min: 16.
		g isZeroInit
			ifTrue: [
				bssOff := (bssOff + align - 1) bitAnd: (align - 1) bitInvert.
				bssOff := bssOff + g byteSize]
			ifFalse: [
				dataOff := (dataOff + align - 1) bitAnd: (align - 1) bitInvert.
				dataList add: {g. dataOff}.
				dataOff := dataOff + g byteSize]].
	bssSize := bssOff.
	dataBytes := ByteArray new: dataOff.
	dataRelocs := OrderedCollection new.
	dataList do: [:pair |
		| g off bytes |
		g := pair at: 1.
		off := pair at: 2.
		bytes := g initData.
		bytes size > 0 ifTrue: [
			dataBytes replaceFrom: off + 1 to: off + bytes size with: bytes startingAt: 1].
		g relocations do: [:rel |
			| rOff target kind symName |
			rOff := off + (rel at: 1).
			target := rel at: 2.
			kind := rel at: 3.
			symName := kind == #string
				ifTrue: ['L_.str.' , target printString]
				ifFalse: [abi mangleSymbol: target].
			dataRelocs add: {rOff. symName. #unsigned64}]]
!
buildJumpTablesSection
	| totalEntries off |
	totalEntries := 0.
	encodedFunctions do: [:ef |
		ef jumpTables do: [:jt | totalEntries := totalEntries + (jt at: 2) size]].
	constBytes := ByteArray new: totalEntries * 8.
	constRelocs := OrderedCollection new.
	off := 0.
	encodedFunctions do: [:ef |
		| fnSym |
		fnSym := ef name.
		ef jumpTables do: [:jt |
			| offsets |
			offsets := jt at: 2.
			offsets do: [:blkOff |
				constBytes uint64At: off + 1 put: blkOff.
				constRelocs add: {off. fnSym. #unsigned64}.
				off := off + 8]]]
! !

!LTCMachOWriter methodsFor: 'symbols and relocations'!
addString: aString
	| pos |
	pos := strStream position.
	1 to: aString size do: [:i | strStream nextPut: ((aString at: i) asciiValue bitAnd: 16rFF)].
	strStream nextPut: 0.
	^pos
!
defineSymbol: symName type: nType sect: nSect desc: nDesc value: nVal
	| strx idx |
	(symIndexMap includesKey: symName) ifTrue: [^symIndexMap at: symName].
	strx := self addString: symName.
	idx := symTable size. "0-based"
	symTable add: {strx. nType. nSect. nDesc. nVal}.
	symIndexMap at: symName put: idx.
	^idx
!
ensureExternSymbol: symName
	^symIndexMap at: symName ifAbsent: [
		| isWeak nDesc |
		isWeak := module weakExternSymbols anySatisfy: [:w | (module abi mangleSymbol: w) = symName].
		nDesc := isWeak ifTrue: [16r0040] ifFalse: [0]. "N_WEAK_REF = 0x0040"
		self defineSymbol: symName type: 16r01 sect: 0 desc: nDesc value: 0]
!
populateSymbolsTextAddr: textAddr cstrAddr: cstrAddr constAddr: constAddr dataAddr: dataAddr bssAddr: bssAddr
	| abi cOff jtOff dataOff bssOff |
	abi := module abi.
	"1. Functions in __text (section 1)."
	encodedFunctions doWithIndex: [:ef :i |
		| off nType |
		off := strTable at: i.
		nType := ef isStatic ifTrue: [16r0E] ifFalse: [16r0F]. "N_SECT vs N_SECT | N_EXT"
		self defineSymbol: ef name type: nType sect: 1 desc: 0 value: textAddr + off].
	"2. String literals in __cstring (section 2)."
	cOff := 0.
	module strings doWithIndex: [:str :i |
		self defineSymbol: 'L_.str.' , i printString type: 16r0E sect: 2 desc: 0 value: cstrAddr + cOff.
		cOff := cOff + str size + 1].
	"3. Jump tables in __const (section 3)."
	jtOff := 0.
	encodedFunctions do: [:ef |
		ef jumpTables do: [:jt |
			self defineSymbol: (jt at: 1) type: 16r0E sect: 3 desc: 0 value: constAddr + jtOff.
			jtOff := jtOff + ((jt at: 2) size * 8)]].
	"4. Globals in __data (section 4) and __bss (section 5)."
	dataOff := 0.
	bssOff := 0.
	module globals do: [:g |
		| align symName nType |
		align := (g alignment max: 8) min: 16.
		symName := abi mangleSymbol: g name.
		nType := g isStatic ifTrue: [16r0E] ifFalse: [16r0F].
		g isZeroInit
			ifTrue: [
				bssOff := (bssOff + align - 1) bitAnd: (align - 1) bitInvert.
				self defineSymbol: symName type: nType sect: 5 desc: 0 value: bssAddr + bssOff.
				bssOff := bssOff + g byteSize]
			ifFalse: [
				dataOff := (dataOff + align - 1) bitAnd: (align - 1) bitInvert.
				self defineSymbol: symName type: nType sect: 4 desc: 0 value: dataAddr + dataOff.
				dataOff := dataOff + g byteSize]]
!
resolveRelocationSymbols: relocList
	1 to: relocList size do: [:i |
		| rel symIdx |
		rel := relocList at: i.
		symIdx := self ensureExternSymbol: (rel at: 2).
		rel at: 2 put: symIdx]
!
writeRelocs: relocList into: out at: startOff
	relocList doWithIndex: [:rel :i |
		| off rAddr symIdx kind rType rPcrel rLen info |
		off := startOff + ((i - 1) * 8).
		rAddr := rel at: 1.
		symIdx := rel at: 2.
		kind := rel at: 3.
		kind == #unsigned64 ifTrue: [rType := 0. rPcrel := 0. rLen := 3].
		kind == #branch26 ifTrue: [rType := 2. rPcrel := 1. rLen := 2].
		kind == #page21 ifTrue: [rType := 3. rPcrel := 1. rLen := 2].
		kind == #pageoff12 ifTrue: [rType := 4. rPcrel := 0. rLen := 2].
		kind == #gotPage21 ifTrue: [rType := 5. rPcrel := 1. rLen := 2].
		kind == #gotPageoff12 ifTrue: [rType := 6. rPcrel := 0. rLen := 2].
		info := (symIdx bitAnd: 16rFFFFFF)
			bitOr: ((rPcrel bitShift: 24)
			bitOr: ((rLen bitShift: 25)
			bitOr: ((1 bitShift: 27)
			bitOr: (rType bitShift: 28)))).
		out uint32At: off + 1 put: rAddr.
		out uint32At: off + 5 put: info]
!
writeSectionHeaderInto: out at: byteOff sect: sectName seg: segName addr: vmAddr size: sz fileOff: fOff align: alignPow relOff: rOff nReloc: nRel flags: flags
	1 to: sectName size do: [:i | out at: byteOff + i put: (sectName at: i) asciiValue].
	1 to: segName size do: [:i | out at: byteOff + 16 + i put: (segName at: i) asciiValue].
	out uint64At: byteOff + 33 put: vmAddr.
	out uint64At: byteOff + 41 put: sz.
	out uint32At: byteOff + 49 put: fOff.
	out uint32At: byteOff + 53 put: alignPow.
	out uint32At: byteOff + 57 put: rOff.
	out uint32At: byteOff + 61 put: nRel.
	out uint32At: byteOff + 65 put: flags.
	out uint32At: byteOff + 69 put: 0.
	out uint32At: byteOff + 73 put: 0.
	out uint32At: byteOff + 77 put: 0
! !
