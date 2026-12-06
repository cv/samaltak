"AWFY platform layer for Pharo 12."!

Object subclass: #ScriptConsole
	instanceVariableNames: ''
	classVariableNames: ''
	package: 'AWFY'!

Object subclass: #AwfyPlatform
	instanceVariableNames: ''
	classVariableNames: ''
	package: 'AWFY'!

!ScriptConsole class methodsFor: 'printing'!
println: aString
	Stdio stdout nextPutAll: aString; lf; flush
! !

!AwfyPlatform class methodsFor: 'benchmarking'!
defineClass: aSymbol instanceVariables: anArray
	"Define or redefine a subclass of Object in package AWFY."
	^(Object << aSymbol slots: anArray; package: 'AWFY') install
!
microseconds
	^Time microsecondClockValue
!
counters
	"VM parameter indices and names."
	^#(#(7 #fullGCs) #(8 #fullGCMilliseconds) #(9 #scavenges) #(10 #scavengeMilliseconds) #(34 #bytesAllocated) #(75 #cogMethods) #(76 #cogMethodMs) #(77 #cogBlocks) #(78 #cogBlockMs) #(62 #cogCompactions) #(63 #cogCompactionMs))
!
statistics
	^self counters collect: [:each | Smalltalk vm parameterAt: each first]
!
statisticsSince: anArray
	"Answer ' name=delta' per counter."
	| now out |
	now := self statistics.
	out := WriteStream on: String new.
	self counters doWithIndex: [:each :i |
		out space; nextPutAll: each last; nextPut: $=; print: (now at: i) - (anArray at: i)].
	^out contents
! !
