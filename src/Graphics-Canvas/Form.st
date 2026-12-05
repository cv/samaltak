Object subclass: #Form
	instanceVariableNames: 'width height bits version texture uploadedVersion uploadedGeneration dirty stripBytes'
	classVariableNames: ''
	package: 'Graphics-Canvas'!

Form comment: 'I am a 32-bit RGBA image: a Bitmap of width * height words, rows top to bottom, each word one premultiplied pixel with red in the low byte (the memory layout of an RGBA8 texture). Every change bumps my version; Canvas>>image:in: uploads me to a texture when my version changed since the last upload.'!

!Form methodsFor: 'initialization'!
setWidth: w height: h bits: aBitmap
	width := w.
	height := h.
	bits := aBitmap.
	version := 0.
	dirty := #all
! !

!Form methodsFor: 'accessing'!
width
	^width
!
height
	^height
!
extent
	^width @ height
!
bits
	^bits
!
version
	^version
!
changed
	"Note that bits were modified directly."
	dirty := #all.
	version := version + 1
!
changedColumnsFrom: firstColumn to: lastColumn
	"Note that only the 0-based columns firstColumn..lastColumn (wrapping modulo width when firstColumn > lastColumn) changed in bits."
	| x0 x1 old a0 a1 lenA lenB off span |
	(width <= 0 or: [height <= 0 or: [width > 65535]]) ifTrue: [^self changed].
	x0 := firstColumn \\ width.
	x1 := lastColumn \\ width.
	old := dirty.
	old == #all ifFalse: [
		dirty := old isNil
			ifTrue: [(x0 bitShift: 16) + x1]
			ifFalse: [
				a0 := old bitShift: -16.
				a1 := old bitAnd: 16rFFFF.
				lenA := (a1 - a0) \\ width + 1.
				lenB := (x1 - x0) \\ width + 1.
				off := (x0 - a0) \\ width.
				off <= lenA
					ifTrue: [
						span := lenA max: off + lenB.
						span < width
							ifTrue: [(a0 bitShift: 16) + ((a0 + span - 1) \\ width)]
							ifFalse: [#all]]
					ifFalse: [#all]]].
	version := version + 1
! !

!Form methodsFor: 'pixels'!
pixelValueAt: aPoint
	"Answer the packed premultiplied RGBA8 word at aPoint (0-based)."
	^bits at: aPoint y * width + aPoint x + 1
!
pixelValueAt: aPoint put: anInteger
	bits at: aPoint y * width + aPoint x + 1 put: anInteger.
	dirty := #all.
	version := version + 1.
	^anInteger
!
at: aPoint
	"Answer the Color at aPoint (0-based)."
	^self colorFromPixelValue: (self pixelValueAt: aPoint)
!
at: aPoint put: aColor
	self pixelValueAt: aPoint put: aColor premultipliedRGBA8.
	^aColor
!
fill: aColor
	| v |
	v := aColor premultipliedRGBA8.
	1 to: bits size do: [:i | bits at: i put: v].
	dirty := #all.
	version := version + 1
!
colorFromPixelValue: v
	| a |
	a := (v bitShift: -24) bitAnd: 255.
	a = 0 ifTrue: [^Color transparent].
	^Color
		r: (v bitAnd: 255) / a
		g: ((v bitShift: -8) bitAnd: 255) / a
		b: ((v bitShift: -16) bitAnd: 255) / a
		a: a / 255.0
!
pixelComponentNames
	^#('r' 'g' 'b' 'a')
!
pixelComponentsAt: aPoint
	"The bytes of the pixel at aPoint (0-based) as stored: premultiplied r g b a."
	| v |
	v := self pixelValueAt: aPoint.
	^(0 to: 3) collect: [:i | (v bitShift: i * -8) bitAnd: 255]
!
asByteArray
	"Answer my pixels as RGBA bytes."
	| bytes |
	bytes := ByteArray new: width * height * 4.
	1 to: bits size do: [:i | bytes uint32At: i * 4 - 3 put: (bits at: i)].
	^bytes
! !

!Form methodsFor: 'rendering'!
textureOn: aDevice
	"Answer my GPU texture, uploading my bits (or only the dirty columns) if they changed."
	| generation v d |
	(texture isNil or: [texture device ~~ aDevice]) ifTrue: [
		texture := aDevice textureWidth: width height: height format: #rgba8 usage: #(#sampler).
		uploadedGeneration := nil].
	generation := texture generation.
	v := version.
	d := dirty.
	dirty := nil.
	(uploadedGeneration = generation and: [uploadedVersion = v and: [d isNil]]) ifTrue: [^texture].
	(uploadedGeneration = generation and: [d notNil and: [d ~~ #all]])
		ifTrue: [
			uploadedGeneration := nil.
			self uploadDirtyColumns: d to: texture.
			uploadedGeneration := generation]
		ifFalse: [
			self uploadAllTo: texture.
			uploadedGeneration := generation].
	uploadedVersion := v.
	^texture
!
uploadAllTo: aTexture
	| rowBytes bandRows bandBytes y rows |
	(width <= 0 or: [height <= 0]) ifTrue: [^self].
	rowBytes := width * 4.
	rowBytes * height <= 262144 ifTrue: [^aTexture upload: bits].
	bandRows := (262144 // rowBytes) max: 1.
	bandBytes := ByteArray new: (bandRows min: height) * rowBytes.
	y := 0.
	[y < height] whileTrue: [
		rows := (height - y) min: bandRows.
		self copyRowsFrom: y count: rows into: bandBytes.
		aTexture upload: bandBytes x: 0 y: y width: width height: rows bytesPerRow: rowBytes.
		y := y + rows]
!
copyRowsFrom: startRow count: rowCount into: aByteArray
	| src dst n |
	src := startRow * width + 1.
	n := rowCount * width.
	dst := 1.
	0 to: n - 1 do: [:i |
		aByteArray uint32At: dst put: (bits at: src + i).
		dst := dst + 4]
!
uploadDirtyColumns: encoded to: aTexture
	| x0 x1 |
	x0 := encoded bitShift: -16.
	x1 := encoded bitAnd: 16rFFFF.
	x0 <= x1
		ifTrue: [self uploadColumnsFrom: x0 to: x1 to: aTexture]
		ifFalse: [
			self uploadColumnsFrom: x0 to: width - 1 to: aTexture.
			self uploadColumnsFrom: 0 to: x1 to: aTexture]
!
uploadColumnsFrom: x0 to: x1 to: aTexture
	| x chunk w needed dst rowStart |
	x := x0.
	w := width.
	[x <= x1] whileTrue: [
		chunk := (x1 - x + 1) min: 32.
		needed := chunk * height * 4.
		(stripBytes isNil or: [stripBytes size < needed]) ifTrue: [
			stripBytes := ByteArray new: (needed max: height * 16)].
		dst := 1.
		0 to: height - 1 do: [:y |
			rowStart := y * w + x + 1.
			0 to: chunk - 1 do: [:dx |
				stripBytes uint32At: dst put: (bits at: rowStart + dx).
				dst := dst + 4]].
		aTexture upload: stripBytes x: x y: 0 width: chunk height: height bytesPerRow: chunk * 4.
		x := x + chunk]
!
isLinearFiltered
	^true
! !

!Form methodsFor: 'printing'!
printOn: aStream
	aStream nextPutAll: 'a Form('; print: width; nextPut: $x; print: height; nextPut: $)
! !

!Form class methodsFor: 'instance creation'!
width: w height: h
	^self new setWidth: w height: h bits: (Bitmap new: w * h)
!
extent: aPoint
	^self width: aPoint x height: aPoint y
!
width: w height: h bits: aBitmap
	^self new setWidth: w height: h bits: aBitmap
! !

!Form methodsFor: 'copying'!
croppedTo: aRectangle
	"Copy the enclosing pixel rectangle, clipped to my bounds."
	| rect result left top right bottom |
	left := aRectangle left floor max: 0.
	top := aRectangle top floor max: 0.
	right := aRectangle right ceiling min: width.
	bottom := aRectangle bottom ceiling min: height.
	(right <= left or: [bottom <= top]) ifTrue: [self error: 'Empty screenshot region'].
	rect := left @ top corner: right @ bottom.
	result := Form extent: rect extent.
	0 to: result height - 1 do: [:y |
		0 to: result width - 1 do: [:x |
			result pixelValueAt: x @ y put: (self pixelValueAt: (x + left) @ (y + top))]].
	^result
! !

!Form methodsFor: 'converting'!
pngBytes
	^PNGWriter bytesForForm: self
! !
