Object subclass: #FormTestTexture
	instanceVariableNames: 'width height uploads bytes'
	classVariableNames: ''
	package: 'Tests-Graphics'!

FormTestTexture comment: 'Mock device and texture for FormTest: I record each upload (full or partial column strip) and mirror the uploaded RGBA8 pixels so tests can compare against the Form.'!

!FormTestTexture methodsFor: 'device'!
textureWidth: w height: h format: aSymbol usage: anArray
	width := w.
	height := h.
	uploads := OrderedCollection new.
	bytes := ByteArray new: w * h * 4.
	^self
! !

!FormTestTexture methodsFor: 'texture'!
device
	^self
!
generation
	^1
!
upload: data
	uploads add: {#full. data. 0. width}.
	(data isKindOf: Bitmap)
		ifTrue: [1 to: data size do: [:i | bytes uint32At: i * 4 - 3 put: (data at: i)]]
		ifFalse: [bytes replaceFrom: 1 to: bytes size with: data startingAt: 1]
!
upload: data x: x y: y width: w height: h bytesPerRow: stride
	uploads add: {#partial. data. x. w}.
	0 to: h - 1 do: [:row | | src dst |
		src := row * stride + 1.
		dst := ((y + row) * width + x) * 4 + 1.
		bytes replaceFrom: dst to: dst + (w * 4) - 1 with: data startingAt: src]
!
uploads
	^uploads
!
pixelValueAt: aPoint
	^bytes uint32At: (aPoint y * width + aPoint x) * 4 + 1
! !

TestCase subclass: #FormTest
	instanceVariableNames: 'form texture'
	classVariableNames: ''
	package: 'Tests-Graphics'!

FormTest comment: 'I test Form dirty-column uploads: full upload first, then partial column strips (including ring wrap-around and merged ranges), reusing the strip ByteArray and keeping the texture pixels identical to the Form.'!

!FormTest methodsFor: 'running'!
setUp
	form := Form width: 10 height: 4.
	texture := FormTestTexture new
! !

!FormTest methodsFor: 'support'!
paintColumn: x value: v
	| bits w |
	bits := form bits.
	w := form width.
	0 to: form height - 1 do: [:y | bits at: y * w + x + 1 put: v + y]
!
assertPixelsMatch
	0 to: form height - 1 do: [:y |
		0 to: form width - 1 do: [:x |
			self assert: (texture pixelValueAt: x @ y) equals: (form pixelValueAt: x @ y)]]
! !

!FormTest methodsFor: 'tests'!
testUploadsDirtyColumnsAndReusesStripBuffer
	| buf1 buf2 |
	form fill: Color white.
	form textureOn: texture.
	self assert: texture uploads size equals: 1.
	self assert: texture uploads first first equals: #full.
	self assertPixelsMatch.
	"Clean form does not upload again."
	form textureOn: texture.
	self assert: texture uploads size equals: 1.
	"Paint columns 3..4 and upload only those two columns."
	self paintColumn: 3 value: 16rFF010203.
	self paintColumn: 4 value: 16rFF040506.
	form changedColumnsFrom: 3 to: 4.
	form textureOn: texture.
	self assert: texture uploads size equals: 2.
	self assert: (texture uploads last at: 1) equals: #partial.
	self assert: (texture uploads last at: 3) equals: 3.
	self assert: (texture uploads last at: 4) equals: 2.
	buf1 := texture uploads last at: 2.
	self assert: buf1 class equals: ByteArray.
	self assertPixelsMatch.
	"Next partial upload reuses the same ByteArray."
	self paintColumn: 5 value: 16rFF070809.
	form changedColumnsFrom: 4 to: 5.
	form textureOn: texture.
	self assert: texture uploads size equals: 3.
	buf2 := texture uploads last at: 2.
	self assert: buf2 identicalTo: buf1.
	self assertPixelsMatch
!
testUploadsWrappedDirtyColumns
	form fill: Color white.
	form textureOn: texture.
	self paintColumn: 9 value: 16rFF112233.
	self paintColumn: 0 value: 16rFF445566.
	self paintColumn: 1 value: 16rFF778899.
	form changedColumnsFrom: 9 to: 1.
	form textureOn: texture.
	self assert: texture uploads size equals: 3.
	self assert: ((texture uploads at: 2) at: 3) equals: 9.
	self assert: ((texture uploads at: 2) at: 4) equals: 1.
	self assert: ((texture uploads at: 3) at: 3) equals: 0.
	self assert: ((texture uploads at: 3) at: 4) equals: 2.
	self assertPixelsMatch
!
testMergesAdjacentDirtyColumnsBeforeUpload
	form fill: Color white.
	form textureOn: texture.
	self paintColumn: 2 value: 16rFF100001.
	self paintColumn: 3 value: 16rFF100002.
	form changedColumnsFrom: 2 to: 3.
	"A shorter overlapping update must not shrink the pending range."
	form changedColumnsFrom: 2 to: 2.
	self paintColumn: 4 value: 16rFF100003.
	form changedColumnsFrom: 3 to: 4.
	form textureOn: texture.
	self assert: texture uploads size equals: 2.
	self assert: (texture uploads last at: 1) equals: #partial.
	self assert: (texture uploads last at: 3) equals: 2.
	self assert: (texture uploads last at: 4) equals: 3.
	self assertPixelsMatch
!
testNonAdjacentOrFullDirtyFallsBackToFullUpload
	form fill: Color white.
	form textureOn: texture.
	self paintColumn: 1 value: 16rFF200001.
	form changedColumnsFrom: 1 to: 1.
	self paintColumn: 7 value: 16rFF200007.
	form changedColumnsFrom: 7 to: 7.
	form textureOn: texture.
	self assert: texture uploads size equals: 2.
	self assert: texture uploads last first equals: #full.
	self assertPixelsMatch
!
testLargeFormFullUploadUsesBoundedBands
	| large tex |
	large := Form width: 256 height: 300.
	0 to: 299 do: [:y |
		0 to: 255 do: [:x | large bits at: y * 256 + x + 1 put: 16rFF000000 + (y * 256) + x]].
	large changed.
	tex := FormTestTexture new.
	large textureOn: tex.
	self assert: tex uploads size > 1.
	tex uploads do: [:u |
		self assert: (u at: 1) equals: #partial.
		self assert: (u at: 2) size <= 262144].
	self assert: (tex pixelValueAt: 0 @ 0) equals: (large pixelValueAt: 0 @ 0).
	self assert: (tex pixelValueAt: 123 @ 255) equals: (large pixelValueAt: 123 @ 255).
	self assert: (tex pixelValueAt: 255 @ 299) equals: (large pixelValueAt: 255 @ 299)
! !
