!CIndex methodsFor: '*VM-LowtalkCompiler'!
base
	^base
!
index
	^index
! !

!CMember methodsFor: '*VM-LowtalkCompiler'!
base
	^base
!
field
	^field
!
arrow
	^arrow
! !

!CConditional methodsFor: '*VM-LowtalkCompiler'!
condition
	^condition
!
ifTrue
	^ifTrue
!
ifFalse
	^ifFalse
! !

!CStatementExpr methodsFor: '*VM-LowtalkCompiler'!
block
	^block
!
result
	^result
! !

!CLabelAddress methodsFor: '*VM-LowtalkCompiler'!
label
	^label
! !

!CDeclaration methodsFor: '*VM-LowtalkCompiler'!
initializer
	^initializer
!
isStatic
	^isStatic
! !

!CIf methodsFor: '*VM-LowtalkCompiler'!
condition
	^condition
!
thenBlock
	^thenBlock
!
elseBlock
	^elseBlock
! !

!CWhile methodsFor: '*VM-LowtalkCompiler'!
condition
	^condition
!
body
	^body
! !

!CFor methodsFor: '*VM-LowtalkCompiler'!
init
	^init
!
condition
	^condition
!
step
	^step
!
body
	^body
! !

!CSwitch methodsFor: '*VM-LowtalkCompiler'!
expression
	^expression
!
cases
	^cases
!
defaultBlock
	^defaultBlock
! !

!CReturn methodsFor: '*VM-LowtalkCompiler'!
expression
	^expression
! !

!CGoto methodsFor: '*VM-LowtalkCompiler'!
computed
	^computed
! !

!TCFunction methodsFor: '*VM-LowtalkCompiler'!
locals
	^locals
!
body
	^body
! !

!TApprovedFFI methodsFor: '*VM-LowtalkCompiler'!
signature
	^signature
!
native
	^native
!
testOnly
	^testOnly
! !

!VMTranslator methodsFor: '*VM-LowtalkCompiler'!
approvedFFI
	^approvedFFI
!
externNamed: aCName
	externs valuesDo: [:ext | ext cName = aCName ifTrue: [^ext]].
	^nil
!
translateToCFunctions
	"Run type inference and AST generation for the configured arch/os, returning OrderedCollection of TCFunctions without generating C source code."
	| cFunctions |
	cFunctions := OrderedCollection new.
	self checkTargetOSes.
	self checkTargetArchs.
	self assignCNames.
	approvedFFI := TApprovedFFI fromFunctions: (self translatedModules inject: OrderedCollection new into: [:all :m |
		all addAll: m functions values; yourself]).
	self inferSignatures.
	self translatedModules do: [:m |
		(m functions values asSortedCollection: [:a :b | a selector <= b selector]) do: [:f |
			f isFunction ifTrue: [
				[cFunctions add: ((TCodeGenerator translator: self inferring: false) generate: f)]
					on: TranslationError
					do: [:e | errors add: e messageText. e return: nil]]]].
	errors notEmpty ifTrue: [^TranslationError signal: (errors inject: '' into: [:acc :e | acc , e , (String with: Character lf)])].
	^cFunctions
! !

!ByteArray methodsFor: '*VM-LowtalkCompiler'!
uint64At: byteOffset put: anInteger
	| lo hi |
	lo := anInteger bitAnd: 16rFFFFFFFF.
	hi := (anInteger bitShift: -32) bitAnd: 16rFFFFFFFF.
	self uint32At: byteOffset put: lo.
	self uint32At: byteOffset + 4 put: hi.
	^anInteger
! !
