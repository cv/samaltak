Object subclass: #Canvas
	instanceVariableNames: 'bytes next extent scale originX originY clipLeft clipTop clipRight clipBottom scissor opacity batches batch texture building fresh batchPool batchPoolUsed batchesArray'
	classVariableNames: 'GlyphGeneration ReplaysSegments'
	package: 'Graphics-Canvas'!

Canvas comment: 'I am the drawing API widgets see. Coordinates are points (Numbers, Floats welcome); I convert them to device pixels (scale per point), snap rectangles and text baselines to whole device pixels (so a 1-point hairline is exactly 2 device pixels at scale 2) and record quads into vertex bytes. "displayList" freezes what was drawn into a DisplayList for a Renderer.

	| canvas |
	canvas := Canvas extent: 400@300 scale: 2.
	canvas fillRect: (0@0 extent: 400@300) color: Color white.
	canvas drawString: ''Hello'' at: 10@10 font: Font ui color: Color black.
	canvas displayList

Text is drawn glyph by glyph from precomputed vertex templates (GlyphInfo), in Smalltalk, a color emoji as a quad per layer of its color glyphs (Font>>colorClusterEndAt:in:to:); a new batch starts only when the texture source or the clip changes.

Retained drawing: "record: aBlock" answers a DisplaySegment of what aBlock drew; "replay: aSegment" on a later canvas draws it again (copying its vertices, moved by whole device pixels) when the drawing state matches the recorded one, and answers false otherwise, so the caller draws anew. Segments recorded or replayed inside a record: become its parts. "drawFresh: aBlock" refuses every replay inside aBlock (redraw everything); "noteVolatile" marks the segments being recorded as never replayable (they show values computed while drawing). Canvas replaysSegments: false turns replaying off everywhere (to compare with drawing everything anew).'!

!Canvas methodsFor: 'initialization'!
setExtent: aPoint scale: aNumber capacity: byteCount
	^self setExtent: aPoint scale: aNumber buffer: (ByteArray new: byteCount)
!
setExtent: aPoint scale: aNumber buffer: aByteArray
	extent := aPoint.
	scale := aNumber.
	bytes := aByteArray.
	next := 1.
	originX := 0.
	originY := 0.
	clipLeft := 0.
	clipTop := 0.
	clipRight := (aPoint x * aNumber) ceiling.
	clipBottom := (aPoint y * aNumber) ceiling.
	scissor := nil.
	opacity := 1.
	batches := OrderedCollection new.
	texture := nil.
	batch := DisplayBatch texture: nil scissor: nil first: 0.
	building := OrderedCollection new.
	fresh := false
!
resetForExtent: aPoint scale: aNumber buffer: aByteArray
	"Reuse this Canvas with aByteArray as its scratch vertex storage (only for transient DisplayLists consumed immediately)."
	extent := aPoint.
	scale := aNumber.
	bytes := aByteArray.
	next := 1.
	originX := 0.
	originY := 0.
	clipLeft := 0.
	clipTop := 0.
	clipRight := (aPoint x * aNumber) ceiling.
	clipBottom := (aPoint y * aNumber) ceiling.
	scissor := nil.
	opacity := 1.
	batches isNil ifTrue: [batches := OrderedCollection new] ifFalse: [batches reset].
	batchPool isNil ifTrue: [batchPool := OrderedCollection new: 16].
	batchPoolUsed := 0.
	texture := nil.
	batch := self newBatchTexture: nil scissor: nil first: 0 dx: 0 dy: 0.
	building isNil ifTrue: [building := OrderedCollection new] ifFalse: [building reset].
	fresh := false
! !

!Canvas methodsFor: 'private'!
setOriginX: x y: y clipLeft: l top: t right: r bottom: b scissor: anArrayOrNil opacity: aNumber
	originX := x.
	originY := y.
	clipLeft := l.
	clipTop := t.
	clipRight := r.
	clipBottom := b.
	opacity := aNumber.
	self setScissor: anArrayOrNil
! !

!Canvas methodsFor: 'accessing'!
extent
	^extent
!
scale
	^scale
!
origin
	"The current translation in points."
	^originX @ originY
!
clipRect
	"The current clip in my coordinates (points)."
	^Rectangle
		left: clipLeft / scale - originX right: clipRight / scale - originX
		top: clipTop / scale - originY bottom: clipBottom / scale - originY
!
opacity
	^opacity
!
vertexCount
	^next - 1 // 40
!
quadCount
	^next - 1 // 240
!
deviceRectOf: aRectangle
	"aRectangle (points, in my coordinates) snapped to device pixels as I would fill it."
	^Rectangle
		left: (self deviceX: aRectangle left) right: (self deviceX: aRectangle right)
		top: (self deviceY: aRectangle top) bottom: (self deviceY: aRectangle bottom)
!
nextByteOffset
	^next
! !

!Canvas methodsFor: 'drawing'!
fillRect: aRectangle color: aColor
	self fillLeft: aRectangle left top: aRectangle top right: aRectangle right bottom: aRectangle bottom color: aColor
!
fillLeft: left top: top right: right bottom: bottom color: aColor
	"Fill the rectangle (points, edges snapped to device pixels)."
	| x0 y0 x1 y1 |
	x0 := self deviceX: left.
	x1 := self deviceX: right.
	y0 := self deviceY: top.
	y1 := self deviceY: bottom.
	(x1 <= clipLeft or: [x0 >= clipRight or: [y1 <= clipTop or: [y0 >= clipBottom]]]) ifTrue: [^self].
	(x1 <= x0 or: [y1 <= y0]) ifTrue: [^self].
	self quadX0: x0 y0: y0 x1: x1 y1: y1 color: (self pack: aColor) mode: 0
!
strokeRect: aRectangle color: aColor width: lineWidth
	"Draw a frame of lineWidth points inside aRectangle (like a CSS border)."
	| l t r b w |
	l := aRectangle left.
	t := aRectangle top.
	r := aRectangle right.
	b := aRectangle bottom.
	w := lineWidth.
	self fillLeft: l top: t right: r bottom: t + w color: aColor.
	self fillLeft: l top: b - w right: r bottom: b color: aColor.
	self fillLeft: l top: t + w right: l + w bottom: b - w color: aColor.
	self fillLeft: r - w top: t + w right: r bottom: b - w color: aColor
!
line: startPoint to: endPoint color: aColor width: lineWidth
	"Horizontal and vertical lines cover the pixels to the right of / below the line from startPoint to endPoint (so line: 0@10 to: 100@10 width: 1 fills the row of points 10..11); other lines are antialiased quads centered on the line."
	self lineX0: startPoint x y0: startPoint y x1: endPoint x y1: endPoint y color: aColor width: lineWidth
!
lineX0: x0 y0: y0 x1: x1 y1: y1 color: aColor width: lineWidth
	y0 = y1 ifTrue: [^self fillLeft: (x0 min: x1) top: y0 right: (x0 max: x1) bottom: y0 + lineWidth color: aColor].
	x0 = x1 ifTrue: [^self fillLeft: x0 top: (y0 min: y1) right: x0 + lineWidth bottom: (y0 max: y1) color: aColor].
	self antialiasedLineX0: x0 + originX * scale y0: y0 + originY * scale x1: x1 + originX * scale y1: y1 + originY * scale
		width: lineWidth * scale color: (self pack: aColor)
!
pattern: aSymbol in: aRectangle
	self pattern: aSymbol in: aRectangle color: Color ink
!
pattern: aSymbol in: aRectangle color: aColor
	"Fill aRectangle with a procedural pattern, computed per device pixel from the rectangle's top-left: #halftone (the Blue Book desk: a 1-point dot in every 2×2-point cell), #stripes (1-point horizontal lines, 1 point apart: focused title bars), #verticalStripes, #diagonalStripes (4-point bands at 45 degrees: busy bars), #checkerboard."
	self pattern: aSymbol left: aRectangle left top: aRectangle top right: aRectangle right bottom: aRectangle bottom color: aColor
!
pattern: aSymbol left: left top: top right: right bottom: bottom color: aColor
	| cell mode variant |
	cell := scale.
	mode := DisplayList modeStripes.
	variant := 0.
	aSymbol == #halftone ifTrue: [mode := DisplayList modeHalftone].
	aSymbol == #checkerboard ifTrue: [mode := DisplayList modeHalftone. variant := 1].
	aSymbol == #verticalStripes ifTrue: [variant := 1].
	aSymbol == #diagonalStripes ifTrue: [variant := 2. cell := 4 * scale].
	self pattern: mode variant: variant cell: cell left: left top: top right: right bottom: bottom color: aColor
!
pattern: mode variant: variant cell: cell in: aRectangle color: aColor
	self pattern: mode variant: variant cell: cell left: aRectangle left top: aRectangle top right: aRectangle right bottom: aRectangle bottom color: aColor
!
pattern: mode variant: variant cell: cell left: left top: top right: right bottom: bottom color: aColor
	| x0 y0 x1 y1 |
	x0 := self deviceX: left.
	x1 := self deviceX: right.
	y0 := self deviceY: top.
	y1 := self deviceY: bottom.
	(x1 <= clipLeft or: [x0 >= clipRight or: [y1 <= clipTop or: [y0 >= clipBottom]]]) ifTrue: [^self].
	(x1 <= x0 or: [y1 <= y0]) ifTrue: [^self].
	self quadX0: x0 y0: y0 x1: x1 y1: y1 color: (self pack: aColor)
		mode: mode + ((cell rounded max: 1) bitShift: 8) + (variant bitShift: 16)
!
image: anImage in: aRectangle
	"Draw anImage (a Form or a Surface) scaled into aRectangle."
	self image: anImage fromLeft: 0 top: 0 right: anImage width bottom: anImage height
		left: aRectangle left top: aRectangle top right: aRectangle right bottom: aRectangle bottom
!
image: anImage from: sourceRect in: aRectangle
	"Draw the part sourceRect (pixels of anImage) scaled into aRectangle (points)."
	self image: anImage fromLeft: sourceRect left top: sourceRect top right: sourceRect right bottom: sourceRect bottom
		left: aRectangle left top: aRectangle top right: aRectangle right bottom: aRectangle bottom
!
image: anImage fromLeft: u0 top: v0 right: u1 bottom: v1 left: left top: top right: right bottom: bottom
	| x0 y0 x1 y1 p |
	x0 := self deviceX: left.
	x1 := self deviceX: right.
	y0 := self deviceY: top.
	y1 := self deviceY: bottom.
	(x1 <= clipLeft or: [x0 >= clipRight or: [y1 <= clipTop or: [y0 >= clipBottom]]]) ifTrue: [^self].
	(x1 <= x0 or: [y1 <= y0]) ifTrue: [^self].
	self useTexture: anImage.
	p := self reserveQuad.
	bytes float32At: p put: x0.
	bytes float32At: p + 4 put: y0.
	bytes float32At: p + 8 put: x1.
	bytes float32At: p + 12 put: y1.
	bytes uint32At: p + 16 put: u0 rounded + (v0 rounded bitShift: 16).
	bytes uint32At: p + 20 put: u1 rounded + (v1 rounded bitShift: 16).
	bytes uint32At: p + 24 put: (self pack: Color white).
	bytes uint32At: p + 28 put: DisplayList modeImage.
	self replicateVertexAt: p
!
record: aBlock
	"Draw aBlock and answer a DisplaySegment of what it drew, for replay: on a later canvas. If aBlock does not complete (an exception, or another Process terminates mine wherever it is, as Window>>close does) there is no segment: what was drawn belongs to the segment recorded around this one."
	| segment |
	self closeRun.
	segment := DisplaySegment scale: scale opacity: opacity deviceX: originX * scale deviceY: originY * scale
		clipLeft: clipLeft top: clipTop right: clipRight bottom: clipBottom.
	segment glyphGeneration: GlyphGeneration.
	segment runStart: next - 1 // 40.
	building addLast: segment.
	aBlock ifCurtailed: [
		"Only drop segment and those left on it: a Process terminated between two stores leaves their parts and runs half made, not to be read."
		[building isEmpty or: [building removeLast == segment]] whileFalse].
	self closeRun.
	building removeLast.
	segment finish.
	building isEmpty
		ifTrue: [segment compactVerticesOf: bytes]
		ifFalse: [building last addPart: segment dx: 0 dy: 0; runStart: next - 1 // 40].
	^segment
! !

!Canvas methodsFor: 'text'!
drawString: aString at: aPoint font: aFont color: aColor
	"Draw aString with the top-left of its line box (aFont lineHeight high) at aPoint."
	self drawString: aString from: 1 to: aString size x: aPoint x y: aPoint y font: aFont color: aColor
!
drawString: aString atX: x y: y font: aFont color: aColor
	"Draw aString with the top-left of its line box (aFont lineHeight high) at x @ y."
	self drawString: aString from: 1 to: aString size x: x y: y font: aFont color: aColor
!
drawString: aString from: start to: stop at: aPoint font: aFont color: aColor
	self drawString: aString from: start to: stop x: aPoint x y: aPoint y font: aFont color: aColor
!
drawString: aString from: start to: stop x: x y: y font: aFont color: aColor
	| string baseline penX color glyphs advances phases b cp adv q xi phase info template p limit i j |
	aFont scale = scale ifFalse: [
		^self drawString: aString from: start to: stop x: x y: y font: (aFont atScale: scale) color: aColor].
	stop < start ifTrue: [^self].
	string := aFont isUppercase ifTrue: [aString asUppercase] ifFalse: [aString].
	baseline := self deviceY: y + aFont baselineOffset.
	(baseline - (aFont lineHeight * scale) >= clipBottom or: [baseline + (aFont lineHeight * scale) <= clipTop]) ifTrue: [^self].
	penX := (x + originX * scale) asFloat.
	limit := clipRight + 0.0.
	color := self pack: aColor.
	glyphs := aFont glyphTable.
	advances := aFont deviceAdvances.
	phases := aFont phases.
	i := start.
	[i <= stop] whileTrue: [
		penX >= limit ifTrue: [^self].
		cp := (string at: i) value.
		((cp >= 16r203C or: [i < stop and: [(string at: i + 1) value >= 16r203C]])
				and: [(j := aFont colorClusterEndAt: i in: string to: stop) > 0])
			ifTrue: [
				penX := self drawColorGlyphs: (aFont colorGlyphsFrom: i to: j in: string) at: penX baseline: baseline font: aFont color: aColor.
				i := j + 1]
			ifFalse: [
				q := penX * phases + 0.5.
				q := q >= 0 ifTrue: [q truncated] ifFalse: [q floor].
				xi := q // phases.
				phase := q - (xi * phases).
				cp < 256
					ifTrue: [
						adv := advances at: cp + 1.
						(info := glyphs at: cp * phases + phase + 1) isNil ifTrue: [info := aFont glyphForCodePoint: cp phase: phase]]
					ifFalse: [
						adv := aFont deviceAdvanceOf: cp.
						info := aFont glyphForCodePoint: cp phase: phase].
				(template := info template) isNil ifFalse: [
					info page == texture ifFalse: [self useTexture: info page].
					(p := next) + 239 > bytes size ifTrue: [self grow].
					b := bytes.
					b replaceFrom: p to: p + 39 with: template startingAt: 1.
					b uint32At: p + 24 put: color.
					b float32At: p + 32 put: xi.
					b float32At: p + 36 put: baseline.
					b replaceFrom: p + 40 to: p + 79 with: b startingAt: p.
					b replaceFrom: p + 80 to: p + 159 with: b startingAt: p.
					b replaceFrom: p + 160 to: p + 239 with: b startingAt: p.
					next := p + 240].
				penX := penX + adv.
				i := i + 1]]
!
drawColorGlyphs: anArray at: x baseline: baseline font: aFont color: aColor
	"Color emoji (Font>>colorClusterEndAt:in:to:) from the pen x (device pixels; at whole pixels): a quad per layer in its palette color with aColor's alpha, aColor itself for the text color layers. Answer the pen after them."
	| penX text alpha xi layers info c p |
	penX := x.
	text := self pack: aColor.
	alpha := aColor alpha * opacity.
	anArray do: [:glyph |
		xi := (penX + 0.5) floor.
		layers := aFont colorLayersOf: glyph.
		1 to: layers size by: 2 do: [:k |
			info := aFont colorLayerGlyph: (layers at: k).
			c := layers at: k + 1.
			info isBlank ifFalse: [
				info page == texture ifFalse: [self useTexture: info page].
				p := self reserveQuad.
				bytes replaceFrom: p to: p + 39 with: info template startingAt: 1.
				bytes uint32At: p + 24 put: (c isNil ifTrue: [text] ifFalse: [c premultipliedRGBA8Times: alpha]).
				bytes float32At: p + 32 put: xi.
				bytes float32At: p + 36 put: baseline.
				self replicateVertexAt: p]].
		penX := penX + (aFont deviceAdvanceOfColorGlyph: glyph)].
	^penX
!
drawString: aString in: aRectangle font: aFont color: aColor align: alignSymbol
	"Draw aString in one line, vertically centered in aRectangle, aligned #left, #center or #right."
	| x y |
	x := aRectangle left.
	alignSymbol == #center ifTrue: [x := aRectangle left + (aRectangle width - (aFont widthOf: aString) / 2)].
	alignSymbol == #right ifTrue: [x := aRectangle right - (aFont widthOf: aString)].
	y := aRectangle top + (aRectangle height - aFont lineHeight / 2).
	self drawString: aString atX: x y: y font: aFont color: aColor
!
measure: aString font: aFont
	"Answer the size (points) of aString's line box."
	^(aFont widthOf: aString) @ aFont lineHeight
! !

!Canvas methodsFor: 'state'!
translateBy: aPoint during: aBlock
	"Draw with the origin moved by aPoint."
	| ox oy |
	ox := originX.
	oy := originY.
	originX := originX + aPoint x.
	originY := originY + aPoint y.
	^aBlock ensure: [originX := ox. originY := oy]
!
clip: aRectangle during: aBlock
	"Draw only inside aRectangle (intersected with the current clip)."
	| l t r b oldScissor |
	l := clipLeft.
	t := clipTop.
	r := clipRight.
	b := clipBottom.
	oldScissor := scissor.
	clipLeft := (self deviceX: aRectangle left) max: l.
	clipTop := (self deviceY: aRectangle top) max: t.
	clipRight := (self deviceX: aRectangle right) min: r.
	clipBottom := (self deviceY: aRectangle bottom) min: b.
	clipRight := clipRight max: clipLeft.
	clipBottom := clipBottom max: clipTop.
	self setScissor: (Array with: clipLeft with: clipTop with: clipRight - clipLeft with: clipBottom - clipTop).
	^aBlock ensure: [
		clipLeft := l. clipTop := t. clipRight := r. clipBottom := b.
		self setScissor: oldScissor]
!
drawRetainedChild: aView
	"Translate to aView's position, clip to its local bounds, and draw it retained."
	| bnd ox oy l t r b oldScissor cLeft cTop cRight cBottom |
	bnd := aView bounds.
	ox := originX.
	oy := originY.
	l := clipLeft.
	t := clipTop.
	r := clipRight.
	b := clipBottom.
	originX := ox + bnd left.
	originY := oy + bnd top.
	cLeft := (self deviceX: 0) max: l.
	cTop := (self deviceY: 0) max: t.
	cRight := (self deviceX: bnd width) min: r.
	cBottom := (self deviceY: bnd height) min: b.
	(cRight <= cLeft or: [cBottom <= cTop]) ifTrue: [
		originX := ox.
		originY := oy.
		^self].
	oldScissor := scissor.
	clipLeft := cLeft.
	clipTop := cTop.
	clipRight := cRight.
	clipBottom := cBottom.
	(oldScissor notNil
		and: [(oldScissor at: 1) = clipLeft
		and: [(oldScissor at: 2) = clipTop
		and: [(oldScissor at: 3) = (clipRight - clipLeft)
		and: [(oldScissor at: 4) = (clipBottom - clipTop)]]]])
		ifFalse: [self setScissor: (Array with: clipLeft with: clipTop with: clipRight - clipLeft with: clipBottom - clipTop)].
	[aView drawRetainedOn: self] ifCurtailed: [
		originX := ox. originY := oy.
		clipLeft := l. clipTop := t. clipRight := r. clipBottom := b.
		self setScissor: oldScissor].
	originX := ox.
	originY := oy.
	clipLeft := l.
	clipTop := t.
	clipRight := r.
	clipBottom := b.
	self setScissor: oldScissor
!
alpha: aNumber during: aBlock
	"Draw with all colors' alpha multiplied by aNumber."
	| old |
	old := opacity.
	opacity := opacity * aNumber.
	^aBlock ensure: [opacity := old]
! !

!Canvas methodsFor: 'retained drawing'!
replay: aSegment
	"Draw aSegment again and answer true if it is valid here: recorded at my scale and opacity, in my clip relative to the origin, at an origin whole device pixels away from mine. Answer false (drawing nothing) otherwise, inside drawFresh:, for a volatile segment, or when replaying is off."
	| x y |
	(fresh or: [aSegment isVolatile or: [ReplaysSegments == false or: [aSegment glyphGeneration ~~ GlyphGeneration]]]) ifTrue: [^false].
	(aSegment scale = scale and: [aSegment opacity = opacity]) ifFalse: [^false].
	x := originX * scale - aSegment deviceX.
	y := originY * scale - aSegment deviceY.
	(x = x truncated and: [y = y truncated]) ifFalse: [^false].
	x := x truncated.
	y := y truncated.
	(clipLeft - x = aSegment clipLeft and: [clipTop - y = aSegment clipTop
		and: [clipRight - x = aSegment clipRight and: [clipBottom - y = aSegment clipBottom]]]) ifFalse: [^false].
	self closeRun.
	self append: aSegment dx: x dy: y.
	building isEmpty ifFalse: [building last addPart: aSegment dx: x dy: y; runStart: next - 1 // 40].
	^true
!
drawFresh: aBlock
	"Evaluate aBlock with replay: refusing every segment: everything is drawn (and recorded) anew."
	| old |
	old := fresh.
	fresh := true.
	^aBlock ensure: [fresh := old]
!
isFresh
	^fresh or: [ReplaysSegments == false]
!
emptyCopy
	"A new empty canvas in my drawing state (extent, scale, origin, clip, opacity), e.g. to compare a replay with drawing anew."
	^(self class extent: extent scale: scale) setOriginX: originX y: originY clipLeft: clipLeft top: clipTop right: clipRight bottom: clipBottom scissor: scissor opacity: opacity
!
noteVolatile
	"What is being drawn was computed while drawing: the segments being recorded must not be replayed."
	building do: [:each | each beVolatile]
! !

!Canvas methodsFor: 'finishing'!
displayList
	"Freeze what was drawn into a DisplayList. I must not be used afterwards."
	| list |
	self closeBatch.
	list := DisplayList
		vertices: bytes count: next - 1 // 40
		batches: batches asArray
		extent: extent scale: scale.
	bytes := nil.
	^list
!
displayListInto: aDisplayList
	"Freeze what was drawn into an exclusively owned DisplayList."
	| arr n |
	self closeBatch.
	batchPool isNil
		ifTrue: [arr := batches asArray]
		ifFalse: [
			n := batches size.
			(batchesArray notNil and: [batchesArray size = n]) ifFalse: [batchesArray := Array new: n].
			1 to: n do: [:i | batchesArray at: i put: (batches at: i)].
			batchPoolUsed + 1 to: batchPool size do: [:i |
				(batchPool at: i) setTexture: nil scissor: nil first: 0 count: 0 dx: 0 dy: 0].
			arr := batchesArray].
	aDisplayList setVertices: bytes count: next - 1 // 40 batches: arr extent: extent scale: scale.
	bytes := nil.
	^aDisplayList
! !

!Canvas methodsFor: 'private'!
exactDeviceRectOf: aRectangle
	"aRectangle (points, in my coordinates) in device pixels, not snapped."
	^(aRectangle left + originX * scale) @ (aRectangle top + originY * scale) corner: (aRectangle right + originX * scale) @ (aRectangle bottom + originY * scale)
!
deviceX: x
	"Snap a horizontal coordinate (points, before translation) to device pixels."
	| d |
	d := x + originX * scale + 0.5.
	^d >= 0 ifTrue: [d truncated] ifFalse: [d floor]
!
deviceY: y
	| d |
	d := y + originY * scale + 0.5.
	^d >= 0 ifTrue: [d truncated] ifFalse: [d floor]
!
pack: aColor
	opacity = 1 ifTrue: [^aColor premultipliedRGBA8].
	^aColor premultipliedRGBA8Times: opacity
!
reserveQuad
	"Answer the byte index of a fresh quad with no per-vertex translation."
	| p |
	(p := next) + 239 > bytes size ifTrue: [self grow].
	bytes float32At: p + 32 put: 0.
	bytes float32At: p + 36 put: 0.
	next := p + 240.
	^p
!
grow
	| newBytes |
	newBytes := ByteArray new: bytes size * 2.
	newBytes replaceFrom: 1 to: next - 1 with: bytes startingAt: 1.
	bytes := newBytes
!
closeRun
	"Freeze what was drawn since the current segment's last part into a leaf part."
	| top v n |
	building isEmpty ifTrue: [^self].
	top := building last.
	v := next - 1 // 40.
	n := v - top runStart.
	n > 0 ifTrue: [top addPart: (self leafFrom: top runStart count: n) dx: 0 dy: 0].
	top runStart: v
!
leafFrom: firstVertex count: n
	"A leaf DisplaySegment of my vertices firstVertex .. firstVertex + n - 1 (the last ones drawn; they are never overwritten, so the leaf refers to them) with their batches."
	| list end i b start stop |
	end := firstVertex + n.
	list := OrderedCollection new.
	i := batches size.
	[i >= 1 and: [(b := batches at: i) first + b count > firstVertex]] whileTrue: [
		start := b first max: firstVertex.
		stop := b first + b count min: end.
		stop > start ifTrue: [
			list addFirst: (DisplayBatch texture: b texture scissor: b scissor first: start - firstVertex count: stop - start dx: b dx dy: b dy)].
		i := i - 1].
	start := batch first max: firstVertex.
	end > start ifTrue: [
		list add: (DisplayBatch texture: batch texture scissor: batch scissor first: start - firstVertex count: end - start dx: batch dx dy: batch dy)].
	^DisplaySegment vertices: bytes offset: firstVertex * 40 count: n batches: list asArray
!
append: aSegment dx: x dy: y
	"Copy aSegment's vertices, moved by x @ y device pixels, continuing the current batch where it can."
	| n base parts segBatches i |
	(parts := aSegment parts) isNil ifFalse: [
		i := 1.
		n := parts size.
		[i <= n] whileTrue: [
			self append: (parts at: i) dx: x + (parts at: i + 1) dy: y + (parts at: i + 2).
			i := i + 3].
		^self].
	(n := aSegment vertexCount) = 0 ifTrue: [^self].
	base := next - 1 // 40.
	segBatches := aSegment batches.
	1 to: segBatches size do: [:i | | b s tx ty |
		b := segBatches at: i.
		s := b scissor.
		(s isNil or: [x = 0 and: [y = 0]]) ifFalse: [
			s := Array with: (s at: 1) + x with: (s at: 2) + y with: (s at: 3) with: (s at: 4)].
		tx := b dx + x.
		ty := b dy + y.
		(batch dx = tx and: [batch dy = ty and: [batch scissor = s
			and: [texture isNil or: [b texture isNil or: [texture == b texture]]]]])
			ifTrue: [
				(texture isNil and: [b texture notNil]) ifTrue: [
					texture := b texture.
					batch texture: texture]]
			ifFalse: [
				self closeBatchAt: base + b first.
				texture := b texture.
				batch := self newBatchTexture: texture scissor: s first: base + b first dx: tx dy: ty]].
	[next + (n * 40) - 1 > bytes size] whileTrue: [self grow].
	bytes replaceFrom: next to: next + (n * 40) - 1 with: aSegment vertices startingAt: aSegment byteOffset + 1.
	next := next + (n * 40).
	"Go on drawing in the last batch if it is unmoved and has the current clip."
	(batch dx = 0 and: [batch dy = 0 and: [batch scissor = scissor]]) ifFalse: [
		self closeBatch.
		texture := nil.
		batch := self newBatchTexture: nil scissor: scissor first: next - 1 // 40 dx: 0 dy: 0]
!
replicateVertexAt: p
	"Copy the first vertex of the quad at p to its other five."
	bytes replaceFrom: p + 40 to: p + 79 with: bytes startingAt: p.
	bytes replaceFrom: p + 80 to: p + 159 with: bytes startingAt: p.
	bytes replaceFrom: p + 160 to: p + 239 with: bytes startingAt: p
!
quadX0: x0 y0: y0 x1: x1 y1: y1 color: packedColor mode: mode
	| p |
	p := self reserveQuad.
	bytes float32At: p put: x0.
	bytes float32At: p + 4 put: y0.
	bytes float32At: p + 8 put: x1.
	bytes float32At: p + 12 put: y1.
	"No texels, but written: a reused buffer's old bytes would make equal drawings differ (DisplayListDiff)."
	bytes uint32At: p + 16 put: 0.
	bytes uint32At: p + 20 put: 0.
	bytes uint32At: p + 24 put: packedColor.
	bytes uint32At: p + 28 put: mode.
	self replicateVertexAt: p
!
antialiasedLineX0: x0 y0: y0 x1: x1 y1: y1 width: w color: packedColor
	"A quad around the segment (device pixels), widened by one pixel on each side; each vertex carries its signed distance across the line and the half width, so the fragment shader computes exact coverage."
	| dx dy len rx ry half reach negReach ex ey p |
	dx := x1 - x0.
	dy := y1 - y0.
	len := (dx * dx + (dy * dy)) sqrt.
	len = 0 ifTrue: [^self].
	half := w / 2.0.
	reach := half + 1.0.
	negReach := reach negated.
	rx := dy negated / len * reach.
	ry := dx / len * reach.
	ex := dx / len * 0.5.
	ey := dy / len * 0.5.
	p := self reserveQuad.
	"Corner 1 at p, then replicate shared fields (+8, +12, +16=reach, +20=half, +24=color, +28=mode, +32=0, +36=0) to all 6 vertices."
	bytes float32At: p put: x0 - ex + rx.
	bytes float32At: p + 4 put: y0 - ey + ry.
	bytes float32At: p + 8 put: 0.
	bytes float32At: p + 12 put: 0.
	bytes float32At: p + 16 put: reach.
	bytes float32At: p + 20 put: half.
	bytes uint32At: p + 24 put: packedColor.
	bytes uint32At: p + 28 put: DisplayList modeLine + DisplayList explicitPosition.
	self replicateVertexAt: p.
	"Vertices 2..6 follow #(1 2 3 2 4 3)."
	bytes float32At: p + 40 put: x1 + ex + rx.
	bytes float32At: p + 44 put: y1 + ey + ry.
	bytes float32At: p + 80 put: x0 - ex - rx.
	bytes float32At: p + 84 put: y0 - ey - ry.
	bytes float32At: p + 96 put: negReach.
	bytes replaceFrom: p + 120 to: p + 159 with: bytes startingAt: p + 40.
	bytes float32At: p + 160 put: x1 + ex - rx.
	bytes float32At: p + 164 put: y1 + ey - ry.
	bytes float32At: p + 176 put: negReach.
	bytes replaceFrom: p + 200 to: p + 239 with: bytes startingAt: p + 80
!
newBatchTexture: aTextureSource scissor: anArrayOrNil first: firstVertex dx: x dy: y
	| b |
	batchPool isNil ifTrue: [
		^DisplayBatch texture: aTextureSource scissor: anArrayOrNil first: firstVertex count: 0 dx: x dy: y].
	batchPoolUsed := batchPoolUsed + 1.
	batchPoolUsed <= batchPool size ifTrue: [
		b := batchPool at: batchPoolUsed.
		b setTexture: aTextureSource scissor: anArrayOrNil first: firstVertex count: 0 dx: x dy: y.
		^b].
	b := DisplayBatch texture: aTextureSource scissor: anArrayOrNil first: firstVertex count: 0 dx: x dy: y.
	batchPool add: b.
	^b
!
useTexture: aTextureSource
	"Make aTextureSource the texture of the current batch, starting a new batch if it already has another one."
	| first |
	texture == aTextureSource ifTrue: [^self].
	texture isNil ifFalse: [
		first := next - 1 // 40.
		first > batch first ifTrue: [
			self closeBatchAt: first.
			batch := self newBatchTexture: nil scissor: scissor first: first dx: 0 dy: 0]].
	texture := aTextureSource.
	batch texture: aTextureSource
!
setScissor: anArrayOrNil
	| first |
	scissor = anArrayOrNil ifTrue: [^self].
	scissor := anArrayOrNil.
	first := next - 1 // 40.
	first = batch first ifTrue: [^batch scissor: scissor].
	self closeBatchAt: first.
	batch := self newBatchTexture: texture scissor: scissor first: first dx: 0 dy: 0
!
closeBatch
	"Finish the current batch (dropping it if empty)."
	self closeBatchAt: next - 1 // 40
!
closeBatchAt: vertexIndex
	"Finish the current batch before vertexIndex (dropping it if empty)."
	| count |
	count := vertexIndex - batch first.
	count > 0 ifTrue: [
		batch count: count.
		batches add: batch]
! !

!Canvas class methodsFor: 'retained drawing'!
glyphsChanged
	"The glyphs are rasterized anew (Font class>>regenerateGlyphs): segments recorded before refer to atlas entries the fonts no longer use, so they are not replayed."
	GlyphGeneration := (GlyphGeneration ifNil: [0]) + 1
!
replaysSegments
	^ReplaysSegments ~~ false
!
replaysSegments: aBoolean
	"false: replay: refuses every segment, so everything is drawn anew (to compare retained drawing with that)."
	ReplaysSegments := aBoolean
! !

!Canvas class methodsFor: 'instance creation'!
extent: aPoint scale: aNumber
	"A canvas for a target of aPoint points at aNumber device pixels per point."
	^self extent: aPoint scale: aNumber capacity: 32768
!
extent: aPoint scale: aNumber capacity: byteCount
	"The same with room for byteCount bytes of vertices before growing (e.g. what the previous frame needed)."
	^self new setExtent: aPoint scale: aNumber capacity: (byteCount max: 2400)
!
extent: aPoint
	^self extent: aPoint scale: Font deviceScale
!
extent: aPoint scale: aNumber buffer: aByteArray
	"Use exclusively owned scratch storage; the caller must not reuse it while the list is in use."
	^self new setExtent: aPoint scale: aNumber buffer: aByteArray
! !

!Canvas class methodsFor: 'vertex writing'!
writeImageQuadIn: bytes at: p x0: x0 y0: y0 x1: x1 y1: y1 u0: u0 v0: v0 u1: u1 v1: v1 color: packedColor
	bytes float32At: p put: x0.
	bytes float32At: p + 4 put: y0.
	bytes float32At: p + 8 put: x1.
	bytes float32At: p + 12 put: y1.
	bytes uint32At: p + 16 put: u0 rounded + (v0 rounded bitShift: 16).
	bytes uint32At: p + 20 put: u1 rounded + (v1 rounded bitShift: 16).
	bytes uint32At: p + 24 put: packedColor.
	bytes uint32At: p + 28 put: DisplayList modeImage.
	bytes float32At: p + 32 put: 0.
	bytes float32At: p + 36 put: 0.
	bytes replaceFrom: p + 40 to: p + 79 with: bytes startingAt: p.
	bytes replaceFrom: p + 80 to: p + 159 with: bytes startingAt: p.
	bytes replaceFrom: p + 160 to: p + 239 with: bytes startingAt: p
! !
