Object subclass: #SlidePainter
	instanceVariableNames: 'canvas scale origin fonts'
	classVariableNames: ''
	package: 'BenchSlides'!

SlidePainter comment: 'I draw on a Canvas in a slide''s design space, 1280 × 720, scaled by scale and moved to origin: points, rectangles, text and the fonts for it (Iosevka Etoile, JetBrains Mono for numbers), the colors of the deck. Fonts are made at their scaled size, so text stays sharp at any window size; fonts is a cache the deck keeps.'!

!SlidePainter methodsFor: 'initialization'!
setCanvas: aCanvas scale: aNumber origin: aPoint fonts: aDictionary
	canvas := aCanvas.
	scale := aNumber.
	origin := aPoint.
	fonts := aDictionary
! !

!SlidePainter methodsFor: 'geometry'!
point: aPoint
	^origin + (aPoint * scale)
!
scale
	^scale
! !

!SlidePainter methodsFor: 'fonts'!
fontOfSize: aNumber face: aString
	| px |
	px := (aNumber * scale * 4) rounded / 4.0.
	^fonts at: aString, ' ', px printString ifAbsentPut: [Font faceNamed: aString size: px]
!
font: aNumber bold: aBoolean
	^self fontOfSize: aNumber face: (aBoolean ifTrue: ['IosevkaEtoile-Bold'] ifFalse: ['IosevkaEtoile-Regular'])
!
mono: aNumber
	^self fontOfSize: aNumber face: 'JetBrainsMono-Regular'
!
widthOf: aString font: aFont
	^(aFont widthOf: aString) / scale
! !

!SlidePainter methodsFor: 'drawing'!
fill: aRectangle color: aColor
	canvas fillRect: ((self point: aRectangle origin) corner: (self point: aRectangle corner)) color: aColor
!
line: aPoint to: anotherPoint color: aColor width: aNumber
	canvas line: (self point: aPoint) to: (self point: anotherPoint) color: aColor width: aNumber * scale
!
text: aString at: aPoint font: aFont color: aColor
	"aPoint: the top-left of the line box."
	canvas drawString: aString at: (self point: aPoint) font: aFont color: aColor
!
text: aString right: x top: y font: aFont color: aColor
	self text: aString at: (x - (self widthOf: aString font: aFont)) @ y font: aFont color: aColor
!
text: aString center: x top: y font: aFont color: aColor
	self text: aString at: (x - ((self widthOf: aString font: aFont) / 2)) @ y font: aFont color: aColor
!
text: aString left: x middle: y font: aFont color: aColor
	"Vertically centered on y."
	self text: aString at: x @ (y - (aFont lineHeight / scale / 2)) font: aFont color: aColor
!
text: aString right: x middle: y font: aFont color: aColor
	self text: aString right: x top: y - (aFont lineHeight / scale / 2) font: aFont color: aColor
!
lineHeightOf: aFont
	^aFont lineHeight / scale
! !

!SlidePainter methodsFor: 'colors'!
background
	^Color hex: 16r191919
!
ink
	^Color hex: 16rEFEFEF
!
dim
	^Color hex: 16r9C9C9C
!
faint
	^Color hex: 16r5A5A5A
!
grid
	^Color hex: 16r2C2C2C
!
accent
	^Color hex: 16r338CED
!
colorOf: aSymbol
	"Each system keeps its color on every slide."
	aSymbol == #opt ifTrue: [^Color hex: 16r338CED].
	aSymbol == #baseline ifTrue: [^Color hex: 16rE76624].
	aSymbol == #pharo12 ifTrue: [^Color hex: 16r00A888].
	aSymbol == #pharo14 ifTrue: [^Color hex: 16rD28E05].
	aSymbol == #none ifTrue: [^Color hex: 16r9887EF].
	aSymbol == #amd64 ifTrue: [^Color hex: 16r9887EF].
	^self dim
! !

!SlidePainter class methodsFor: 'instance creation'!
on: aCanvas scale: aNumber origin: aPoint fonts: aDictionary
	^self new setCanvas: aCanvas scale: aNumber origin: aPoint fonts: aDictionary
! !
