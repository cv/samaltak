Object subclass: #LTCPlatformABI
	instanceVariableNames: 'os arch macros externStructSizes externStructFields symbolAliases'
	classVariableNames: ''
	package: 'VM-LowtalkCompiler'!

LTCPlatformABI comment: 'I describe the target OS and CPU ABI for the direct Lowtalk compiler: symbol mangling, C macro constants, ExternStruct sizes and field offsets, and C library symbol aliases (e.g. stdout -> ___stdoutp on Darwin).'!

!LTCPlatformABI class methodsFor: 'instance creation'!
darwinArm64
	^self new initDarwinArm64
!
linuxX86_64
	^self new initLinuxX86_64
! !

!LTCPlatformABI methodsFor: 'accessing'!
os
	^os
!
arch
	^arch
!
isDarwin
	^os == #darwin
!
isArm64
	^arch == #arm64
!
isLinux
	^os == #linux
!
isX86_64
	^arch == #x86_64
!
pinRegisters
	"Callee-saved GPRs that hold the hottest dispatch-carried locals of a computed-goto function (in rank order), and on ARM64 its jump table base after them."
	^self isX86_64 ifTrue: [#(3 15 14 12 13)] ifFalse: [#(19 20 21 22 23 24)]
!
pinsJumpTableBase
	"x86-64 indexes the absolute jump table directly (jmp [table + i*8]); ARM64 keeps its address in a register."
	^self isArm64
!
mangleSymbol: aCName
	"On Darwin/Mach-O, C symbols have a leading underscore."
	| mapped |
	mapped := symbolAliases at: aCName ifAbsent: [aCName].
	self isDarwin ifTrue: [^'_' , mapped].
	^mapped
!
macroValue: aName ifAbsent: aBlock
	^macros at: aName ifAbsent: aBlock
!
sizeOfType: aCType
	"Exact byte size of aCType on this target ABI (using target offsets for ExternStructs and opaque C types)."
	aCType isConst ifTrue: [^self sizeOfType: aCType base].
	aCType isArray ifTrue: [^(self sizeOfType: aCType element) * aCType count].
	(aCType isStruct or: [aCType isKindOf: COpaqueType]) ifTrue: [
		^externStructSizes at: aCType name ifAbsent: [aCType size]].
	"A typedef the VM declares smaller than the target's (sigset_t on Linux)."
	(aCType isKindOf: CTypedefType) ifTrue: [
		^externStructSizes at: aCType name ifAbsent: [aCType size]].
	^aCType size
!
alignmentOfType: aCType
	aCType isConst ifTrue: [^self alignmentOfType: aCType base].
	aCType isArray ifTrue: [^self alignmentOfType: aCType element].
	(aCType isStruct or: [aCType isKindOf: COpaqueType]) ifTrue: [
		(externStructSizes includesKey: aCType name) ifTrue: [^8].
		^aCType alignment].
	^aCType alignment
!
fieldOffsetOf: aFieldCName in: aStructType
	| map |
	map := externStructFields at: aStructType name ifAbsent: [nil].
	map notNil ifTrue: [
		^map at: aFieldCName ifAbsent: [self error: 'unknown extern struct field: ' , aStructType name , '.' , aFieldCName]].
	^(aStructType fields detect: [:f | f cName = aFieldCName] ifNone: [self error: 'unknown struct field: ' , aStructType name , '.' , aFieldCName]) offset
!
fieldTypeOf: aFieldCName in: aStructType
	^(aStructType fields detect: [:f | f cName = aFieldCName] ifNone: [self error: 'unknown struct field: ' , aStructType name , '.' , aFieldCName]) type
! !

!LTCPlatformABI methodsFor: 'initialization'!
initDarwinArm64
	os := #darwin.
	arch := #arm64.
	symbolAliases := Dictionary new
		at: 'stdout' put: '__stdoutp';
		at: 'stderr' put: '__stderrp';
		at: 'fopen' put: 'fopen$DARWIN_EXTSN';
		at: 'realpath' put: 'realpath$DARWIN_EXTSN';
		yourself.
	self initDarwinMacros.
	self initDarwinExternStructs
!
initDarwinMacros
	macros := Dictionary new.
	#(
		('AF_INET6' 30)
		('AF_UNIX' 1)
		('AF_UNSPEC' 0)
		('AI_NUMERICHOST' 4)
		('AI_NUMERICSERV' 4096)
		('AI_PASSIVE' 1)
		('CLOCK_MONOTONIC' 6)
		('CLOCK_THREAD_CPUTIME_ID' 16)
		('EAGAIN' 35)
		('ECONNABORTED' 53)
		('EINPROGRESS' 36)
		('EINTR' 4)
		('EIO' 5)
		('EISDIR' 21)
		('ENOENT' 2)
		('ENOTDIR' 20)
		('EPERM' 1)
		('EVFILT_TIMER' -7)
		('EV_ADD' 1)
		('EV_DELETE' 2)
		('EV_ONESHOT' 16)
		('EV_RECEIPT' 64)
		('EWOULDBLOCK' 35)
		('FD_CLOEXEC' 1)
		('F_GETFD' 1)
		('F_GETFL' 3)
		('F_SETFD' 2)
		('F_SETFL' 4)
		('IPPROTO_TCP' 6)
		('IUTF8' 16384)
		('MADV_DONTNEED' 4)
		('MAP_ANON' 4096)
		('MAP_FAILED' -1)
		('MAP_FIXED' 16)
		('MAP_JIT' 2048)
		('MAP_NORESERVE' 64)
		('MAP_PRIVATE' 2)
		('NI_NUMERICHOST' 2)
		('NOTE_CRITICAL' 32)
		('NOTE_USECONDS' 2)
		('NSIG' 32)
		('O_APPEND' 8)
		('O_CLOEXEC' 16777216)
		('O_CREAT' 512)
		('O_NONBLOCK' 4)
		('O_RDONLY' 0)
		('O_RDWR' 2)
		('O_TRUNC' 1024)
		('O_WRONLY' 1)
		('POLLERR' 8)
		('POLLHUP' 16)
		('POLLIN' 1)
		('POLLOUT' 4)
		('PROT_EXEC' 4)
		('PROT_READ' 1)
		('PROT_WRITE' 2)
		('RTLD_LOCAL' 4)
		('RTLD_NOW' 2)
		('SA_SIGINFO' 64)
		('SDL_EVENT_FIRST' 0)
		('SDL_EVENT_KEY_DOWN' 768)
		('SDL_EVENT_KEY_UP' 769)
		('SDL_EVENT_LAST' 65535)
		('SDL_EVENT_MOUSE_BUTTON_DOWN' 1025)
		('SDL_EVENT_MOUSE_BUTTON_UP' 1026)
		('SDL_EVENT_MOUSE_MOTION' 1024)
		('SDL_EVENT_MOUSE_WHEEL' 1027)
		('SDL_EVENT_QUIT' 256)
		('SDL_EVENT_TEXT_EDITING' 770)
		('SDL_EVENT_TEXT_INPUT' 771)
		('SDL_EVENT_WINDOW_CLOSE_REQUESTED' 528)
		('SDL_EVENT_WINDOW_DISPLAY_SCALE_CHANGED' 532)
		('SDL_EVENT_WINDOW_EXPOSED' 516)
		('SDL_EVENT_WINDOW_FOCUS_GAINED' 526)
		('SDL_EVENT_WINDOW_FOCUS_LOST' 527)
		('SDL_EVENT_WINDOW_MOUSE_LEAVE' 525)
		('SDL_EVENT_WINDOW_RESIZED' 518)
		('SDL_GETEVENT' 2)
		('SDL_GPU_BLENDFACTOR_ONE' 2)
		('SDL_GPU_BLENDFACTOR_ONE_MINUS_SRC_ALPHA' 8)
		('SDL_GPU_BLENDFACTOR_SRC_ALPHA' 7)
		('SDL_GPU_BLENDOP_ADD' 1)
		('SDL_GPU_BUFFERUSAGE_VERTEX' 1)
		('SDL_GPU_CULLMODE_NONE' 0)
		('SDL_GPU_FILLMODE_FILL' 0)
		('SDL_GPU_FILTER_LINEAR' 1)
		('SDL_GPU_FILTER_NEAREST' 0)
		('SDL_GPU_LOADOP_CLEAR' 1)
		('SDL_GPU_LOADOP_DONT_CARE' 2)
		('SDL_GPU_LOADOP_LOAD' 0)
		('SDL_GPU_PRESENTMODE_IMMEDIATE' 1)
		('SDL_GPU_PRESENTMODE_MAILBOX' 2)
		('SDL_GPU_PRESENTMODE_VSYNC' 0)
		('SDL_GPU_PRIMITIVETYPE_LINELIST' 2)
		('SDL_GPU_PRIMITIVETYPE_LINESTRIP' 3)
		('SDL_GPU_PRIMITIVETYPE_POINTLIST' 4)
		('SDL_GPU_PRIMITIVETYPE_TRIANGLELIST' 0)
		('SDL_GPU_PRIMITIVETYPE_TRIANGLESTRIP' 1)
		('SDL_GPU_SAMPLERADDRESSMODE_CLAMP_TO_EDGE' 2)
		('SDL_GPU_SAMPLERADDRESSMODE_REPEAT' 0)
		('SDL_GPU_SAMPLERMIPMAPMODE_NEAREST' 0)
		('SDL_GPU_SHADERFORMAT_MSL' 16)
		('SDL_GPU_SHADERFORMAT_SPIRV' 2)
		('SDL_GPU_SHADERSTAGE_FRAGMENT' 1)
		('SDL_GPU_SHADERSTAGE_VERTEX' 0)
		('SDL_GPU_STOREOP_STORE' 0)
		('SDL_GPU_SWAPCHAINCOMPOSITION_SDR' 0)
		('SDL_GPU_TEXTUREFORMAT_B8G8R8A8_UNORM' 12)
		('SDL_GPU_TEXTUREFORMAT_INVALID' 0)
		('SDL_GPU_TEXTUREFORMAT_R8G8B8A8_UNORM' 4)
		('SDL_GPU_TEXTUREFORMAT_R8_UNORM' 2)
		('SDL_GPU_TEXTURETYPE_2D' 0)
		('SDL_GPU_TEXTUREUSAGE_COLOR_TARGET' 2)
		('SDL_GPU_TEXTUREUSAGE_SAMPLER' 1)
		('SDL_GPU_TRANSFERBUFFERUSAGE_DOWNLOAD' 1)
		('SDL_GPU_TRANSFERBUFFERUSAGE_UPLOAD' 0)
		('SDL_GPU_VERTEXELEMENTFORMAT_FLOAT' 9)
		('SDL_GPU_VERTEXELEMENTFORMAT_FLOAT2' 10)
		('SDL_GPU_VERTEXELEMENTFORMAT_FLOAT3' 11)
		('SDL_GPU_VERTEXELEMENTFORMAT_FLOAT4' 12)
		('SDL_GPU_VERTEXELEMENTFORMAT_INT' 1)
		('SDL_GPU_VERTEXELEMENTFORMAT_INVALID' 0)
		('SDL_GPU_VERTEXELEMENTFORMAT_UBYTE4' 16)
		('SDL_GPU_VERTEXELEMENTFORMAT_UBYTE4_NORM' 20)
		('SDL_GPU_VERTEXELEMENTFORMAT_UINT' 5)
		('SDL_GPU_VERTEXINPUTRATE_VERTEX' 0)
		('SDL_HINT_IME_IMPLEMENTED_UI' 4345249016)
		('SDL_HINT_MAC_SCROLL_MOMENTUM' 4345249080)
		('SDL_HINT_MOUSE_FOCUS_CLICKTHROUGH' 4345249150)
		('SDL_HINT_QUIT_ON_LAST_WINDOW_CLOSE' 4345249226)
		('SDL_HINT_WINDOW_ACTIVATE_WHEN_SHOWN' 4345249304)
		('SDL_INIT_VIDEO' 32)
		('SDL_KMOD_ALT' 768)
		('SDL_KMOD_CTRL' 192)
		('SDL_KMOD_GUI' 3072)
		('SDL_KMOD_SHIFT' 3)
		('SDL_LOG_CATEGORY_APPLICATION' 0)
		('SDL_LOG_PRIORITY_ERROR' 6)
		('SDL_PIXELFORMAT_RGBA32' 376840196)
		('SDL_PROP_GLOBAL_VIDEO_WAYLAND_WL_DISPLAY_POINTER' 4345249637)
		('SDL_PROP_WINDOW_CREATE_FLAGS_NUMBER' 4345249714)
		('SDL_PROP_WINDOW_CREATE_HEIGHT_NUMBER' 4345249787)
		('SDL_PROP_WINDOW_CREATE_TITLE_STRING' 4345249860)
		('SDL_PROP_WINDOW_CREATE_WAYLAND_SURFACE_ROLE_CUSTOM_BOOLEAN' 4345249955)
		('SDL_PROP_WINDOW_CREATE_WIDTH_NUMBER' 4345250049)
		('SDL_PROP_WINDOW_WAYLAND_SURFACE_POINTER' 4345250125)
		('SDL_SYSTEM_CURSOR_CROSSHAIR' 3)
		('SDL_SYSTEM_CURSOR_DEFAULT' 0)
		('SDL_SYSTEM_CURSOR_EW_RESIZE' 7)
		('SDL_SYSTEM_CURSOR_MOVE' 9)
		('SDL_SYSTEM_CURSOR_NESW_RESIZE' 6)
		('SDL_SYSTEM_CURSOR_NOT_ALLOWED' 10)
		('SDL_SYSTEM_CURSOR_NS_RESIZE' 8)
		('SDL_SYSTEM_CURSOR_NWSE_RESIZE' 5)
		('SDL_SYSTEM_CURSOR_POINTER' 11)
		('SDL_SYSTEM_CURSOR_TEXT' 1)
		('SDL_SYSTEM_CURSOR_WAIT' 2)
		('SDL_WINDOW_BORDERLESS' 16)
		('SDL_WINDOW_HIDDEN' 8)
		('SDL_WINDOW_HIGH_PIXEL_DENSITY' 8192)
		('SDL_WINDOW_MINIMIZED' 64)
		('SDL_WINDOW_NOT_FOCUSABLE' 2147483648)
		('SDL_WINDOW_RESIZABLE' 32)
		('SDL_WINDOW_TRANSPARENT' 1073741824)
		('SEEK_CUR' 1)
		('SEEK_SET' 0)
		('SIGHUP' 1)
		('SIGINT' 2)
		('SIGPIPE' 13)
		('SIGTERM' 15)
		('SIG_DFL' 0)
		('SIG_IGN' 1)
		('SIG_SETMASK' 3)
		('SOCK_STREAM' 1)
		('SOL_SOCKET' 65535)
		('SO_ERROR' 4103)
		('SO_NOSIGPIPE' 4130)
		('SO_REUSEADDR' 4)
		('SSL_ERROR_SYSCALL' 5)
		('SSL_ERROR_WANT_READ' 2)
		('SSL_ERROR_WANT_WRITE' 3)
		('SSL_ERROR_ZERO_RETURN' 6)
		('SSL_MODE_ACCEPT_MOVING_WRITE_BUFFER' 2)
		('SSL_MODE_ENABLE_PARTIAL_WRITE' 1)
		('SSL_OP_IGNORE_UNEXPECTED_EOF' 128)
		('SSL_VERIFY_PEER' 1)
		('TCP_NODELAY' 1)
		('TCSANOW' 0)
		('TIOCSWINSZ' 2148037735)
		('TLSEXT_NAMETYPE_host_name' 0)
		('WNOHANG' 1)
		('X509_V_OK' 0)
		('X_OK' 1)
		('_SC_NPROCESSORS_ONLN' 58)
		('kCVReturnSuccess' 0)
	) do: [:pair | macros at: pair first put: pair second]
!
initDarwinExternStructs
	externStructSizes := Dictionary new.
	externStructFields := Dictionary new.
	#(
		('struct addrinfo' 48 (('ai_addr' 32) ('ai_addrlen' 16) ('ai_canonname' 24) ('ai_family' 4) ('ai_flags' 0) ('ai_next' 40) ('ai_protocol' 12) ('ai_socktype' 8)))
		('struct dirent' 1048 (('d_name' 21)))
		('struct kevent' 32 (('data' 16) ('fflags' 12) ('filter' 8) ('flags' 10) ('ident' 0) ('udata' 24)))
		('struct pollfd' 8 (('events' 4) ('fd' 0) ('revents' 6)))
		('SDL_CommonEvent' 16 (('reserved' 4) ('timestamp' 8) ('type' 0)))
		('SDL_DisplayMode' 40 (('displayID' 0) ('format' 4) ('h' 12) ('pixel_density' 16) ('refresh_rate' 20) ('w' 8)))
		('SDL_Event' 128 (('button' 0) ('common' 0) ('edit' 0) ('key' 0) ('motion' 0) ('padding' 0) ('text' 0) ('type' 0) ('user' 0) ('wheel' 0) ('window' 0)))
		('SDL_FColor' 16 (('a' 12) ('b' 8) ('g' 4) ('r' 0)))
		('SDL_GPUBlitInfo' 96 (('clear_color' 68) ('destination' 32) ('filter' 88) ('flip_mode' 84) ('load_op' 64) ('source' 0)))
		('SDL_GPUBlitRegion' 32 (('h' 28) ('layer_or_depth_plane' 12) ('mip_level' 8) ('texture' 0) ('w' 24) ('x' 16) ('y' 20)))
		('SDL_GPUBufferBinding' 16 (('buffer' 0) ('offset' 8)))
		('SDL_GPUBufferCreateInfo' 12 (('size' 4) ('usage' 0)))
		('SDL_GPUBufferRegion' 16 (('buffer' 0) ('offset' 8) ('size' 12)))
		('SDL_GPUColorTargetBlendState' 32 (('alpha_blend_op' 20) ('color_blend_op' 8) ('color_write_mask' 24) ('dst_alpha_blendfactor' 16) ('dst_color_blendfactor' 4) ('enable_blend' 25) ('src_alpha_blendfactor' 12) ('src_color_blendfactor' 0)))
		('SDL_GPUColorTargetDescription' 36 (('blend_state' 4) ('format' 0)))
		('SDL_GPUColorTargetInfo' 64 (('clear_color' 16) ('layer_or_depth_plane' 12) ('load_op' 32) ('mip_level' 8) ('store_op' 36) ('texture' 0)))
		('SDL_GPUGraphicsPipelineCreateInfo' 168 (('fragment_shader' 8) ('primitive_type' 48) ('rasterizer_state' 52) ('target_info' 136) ('vertex_input_state' 16) ('vertex_shader' 0)))
		('SDL_GPUGraphicsPipelineTargetInfo' 24 (('color_target_descriptions' 0) ('num_color_targets' 8)))
		('SDL_GPURasterizerState' 28 (('cull_mode' 4) ('fill_mode' 0)))
		('SDL_GPUSamplerCreateInfo' 52 (('address_mode_u' 12) ('address_mode_v' 16) ('address_mode_w' 20) ('mag_filter' 4) ('min_filter' 0) ('mipmap_mode' 8)))
		('SDL_GPUShaderCreateInfo' 56 (('code' 8) ('code_size' 0) ('entrypoint' 16) ('format' 24) ('num_samplers' 32) ('num_storage_buffers' 40) ('num_storage_textures' 36) ('num_uniform_buffers' 44) ('stage' 28)))
		('SDL_GPUTextureCreateInfo' 36 (('format' 4) ('height' 16) ('layer_count_or_depth' 20) ('num_levels' 24) ('type' 0) ('usage' 8) ('width' 12)))
		('SDL_GPUTextureRegion' 40 (('d' 36) ('h' 32) ('layer' 12) ('mip_level' 8) ('texture' 0) ('w' 28) ('x' 16) ('y' 20) ('z' 24)))
		('SDL_GPUTextureSamplerBinding' 16 (('sampler' 8) ('texture' 0)))
		('SDL_GPUTextureTransferInfo' 24 (('offset' 8) ('pixels_per_row' 12) ('rows_per_layer' 16) ('transfer_buffer' 0)))
		('SDL_GPUTransferBufferCreateInfo' 12 (('size' 4) ('usage' 0)))
		('SDL_GPUTransferBufferLocation' 16 (('offset' 8) ('transfer_buffer' 0)))
		('SDL_GPUVertexAttribute' 16 (('buffer_slot' 4) ('format' 8) ('location' 0) ('offset' 12)))
		('SDL_GPUVertexBufferDescription' 16 (('input_rate' 8) ('pitch' 4) ('slot' 0)))
		('SDL_GPUVertexInputState' 32 (('num_vertex_attributes' 24) ('num_vertex_buffers' 8) ('vertex_attributes' 16) ('vertex_buffer_descriptions' 0)))
		('SDL_GPUViewport' 24 (('h' 12) ('max_depth' 20) ('min_depth' 16) ('w' 8) ('x' 0) ('y' 4)))
		('SDL_KeyboardEvent' 40 (('down' 36) ('key' 28) ('mod' 32) ('raw' 34) ('repeat' 37) ('reserved' 4) ('scancode' 24) ('timestamp' 8) ('type' 0) ('which' 20) ('windowID' 16)))
		('SDL_MouseButtonEvent' 40 (('button' 24) ('clicks' 26) ('down' 25) ('reserved' 4) ('timestamp' 8) ('type' 0) ('which' 20) ('windowID' 16) ('x' 28) ('y' 32)))
		('SDL_MouseMotionEvent' 48 (('reserved' 4) ('state' 24) ('timestamp' 8) ('type' 0) ('which' 20) ('windowID' 16) ('x' 28) ('y' 32)))
		('SDL_MouseWheelEvent' 56 (('direction' 32) ('mouse_x' 36) ('mouse_y' 40) ('reserved' 4) ('timestamp' 8) ('type' 0) ('which' 20) ('windowID' 16) ('x' 24) ('y' 28)))
		('SDL_Rect' 16 (('h' 12) ('w' 8) ('x' 0) ('y' 4)))
		('SDL_TextEditingEvent' 40 (('length' 36) ('reserved' 4) ('start' 32) ('text' 24) ('timestamp' 8) ('type' 0) ('windowID' 16)))
		('SDL_TextInputEvent' 32 (('reserved' 4) ('text' 24) ('timestamp' 8) ('type' 0) ('windowID' 16)))
		('SDL_UserEvent' 40 (('code' 20) ('data1' 24) ('data2' 32) ('reserved' 4) ('timestamp' 8) ('type' 0) ('windowID' 16)))
		('SDL_WindowEvent' 32 (('data1' 20) ('data2' 24) ('reserved' 4) ('timestamp' 8) ('type' 0) ('windowID' 16)))
		('struct sigaction' 16 (('sa_flags' 12) ('sa_handler' 0) ('sa_mask' 8) ('sa_sigaction' 0)))
		('siginfo_t' 104 (('si_pid' 12) ('si_signo' 0)))
		('struct sockaddr_in' 16 (('sin_family' 1) ('sin_len' 0) ('sin_port' 2)))
		('struct sockaddr_in6' 28 (('sin6_family' 1) ('sin6_len' 0) ('sin6_port' 2)))
		('struct sockaddr_storage' 128 (('ss_data' 2) ('ss_family' 1) ('ss_len' 0)))
		('struct stat' 144 (('st_mode' 4) ('st_mtim' 48) ('st_size' 96)))
		('struct termios' 72 (('c_iflag' 0)))
		('struct timespec' 16 (('tv_nsec' 8) ('tv_sec' 0)))
		('struct timeval' 16 (('tv_sec' 0) ('tv_usec' 8)))
		('struct winsize' 8 (('ws_col' 2) ('ws_row' 0) ('ws_xpixel' 4) ('ws_ypixel' 6)))
		('pthread_mutex_t' 64 ())
		('pthread_cond_t' 48 ())
		('pthread_attr_t' 64 ())
		('pthread_mutexattr_t' 16 ())
		('pthread_condattr_t' 16 ())
		('struct sockaddr' 16 ())
		('CVTimeStamp' 80 ())
		('__m128i' 16 ())
	) do: [:spec |
		| map |
		externStructSizes at: (spec at: 1) put: (spec at: 2).
		map := Dictionary new.
		(spec at: 3) do: [:pair | map at: pair first put: pair second].
		externStructFields at: (spec at: 1) put: map]
!
initLinuxX86_64
	"glibc exports stdout, stderr, fopen and realpath under their C names."
	os := #linux.
	arch := #x86_64.
	symbolAliases := Dictionary new.
	self initLinuxMacros.
	self initLinuxExternStructs
!
initLinuxMacros
	"Debian bookworm glibc x86-64, SDL3, OpenSSL 3, shaderc, wayland-client. String macros are Strings."
	macros := Dictionary new.
	#(
		('AF_INET6' 10)
		('AF_UNIX' 1)
		('AF_UNSPEC' 0)
		('AI_NUMERICHOST' 4)
		('AI_NUMERICSERV' 1024)
		('AI_PASSIVE' 1)
		('CLOCK_MONOTONIC' 1)
		('CLOCK_THREAD_CPUTIME_ID' 3)
		('EAGAIN' 11)
		('ECONNABORTED' 103)
		('EINPROGRESS' 115)
		('EINTR' 4)
		('EIO' 5)
		('EISDIR' 21)
		('ENOENT' 2)
		('ENOTDIR' 20)
		('EPERM' 1)
		('EWOULDBLOCK' 11)
		('FD_CLOEXEC' 1)
		('F_GETFD' 1)
		('F_GETFL' 3)
		('F_SETFD' 2)
		('F_SETFL' 4)
		('IPPROTO_TCP' 6)
		('IUTF8' 16384)
		('MADV_DONTNEED' 4)
		('MAP_ANON' 32)
		('MAP_FAILED' -1)
		('MAP_FIXED' 16)
		('MAP_NORESERVE' 16384)
		('MAP_PRIVATE' 2)
		('NI_NUMERICHOST' 1)
		('NSIG' 65)
		('O_APPEND' 1024)
		('O_CLOEXEC' 524288)
		('O_CREAT' 64)
		('O_NONBLOCK' 2048)
		('O_RDONLY' 0)
		('O_RDWR' 2)
		('O_TRUNC' 512)
		('O_WRONLY' 1)
		('POLLERR' 8)
		('POLLHUP' 16)
		('POLLIN' 1)
		('POLLOUT' 4)
		('PROT_EXEC' 4)
		('PROT_READ' 1)
		('PROT_WRITE' 2)
		('RTLD_LOCAL' 0)
		('RTLD_NOLOAD' 4)
		('RTLD_NOW' 2)
		('SA_SIGINFO' 4)
		('SDL_EVENT_FIRST' 0)
		('SDL_EVENT_KEY_DOWN' 768)
		('SDL_EVENT_KEY_UP' 769)
		('SDL_EVENT_LAST' 65535)
		('SDL_EVENT_MOUSE_BUTTON_DOWN' 1025)
		('SDL_EVENT_MOUSE_BUTTON_UP' 1026)
		('SDL_EVENT_MOUSE_MOTION' 1024)
		('SDL_EVENT_MOUSE_WHEEL' 1027)
		('SDL_EVENT_QUIT' 256)
		('SDL_EVENT_TEXT_EDITING' 770)
		('SDL_EVENT_TEXT_INPUT' 771)
		('SDL_EVENT_WINDOW_CLOSE_REQUESTED' 528)
		('SDL_EVENT_WINDOW_DISPLAY_SCALE_CHANGED' 532)
		('SDL_EVENT_WINDOW_EXPOSED' 516)
		('SDL_EVENT_WINDOW_FOCUS_GAINED' 526)
		('SDL_EVENT_WINDOW_FOCUS_LOST' 527)
		('SDL_EVENT_WINDOW_MOUSE_LEAVE' 525)
		('SDL_EVENT_WINDOW_RESIZED' 518)
		('SDL_GETEVENT' 2)
		('SDL_GPU_BLENDFACTOR_ONE' 2)
		('SDL_GPU_BLENDFACTOR_ONE_MINUS_SRC_ALPHA' 8)
		('SDL_GPU_BLENDFACTOR_SRC_ALPHA' 7)
		('SDL_GPU_BLENDOP_ADD' 1)
		('SDL_GPU_BUFFERUSAGE_VERTEX' 1)
		('SDL_GPU_CULLMODE_NONE' 0)
		('SDL_GPU_FILLMODE_FILL' 0)
		('SDL_GPU_FILTER_LINEAR' 1)
		('SDL_GPU_FILTER_NEAREST' 0)
		('SDL_GPU_LOADOP_CLEAR' 1)
		('SDL_GPU_LOADOP_DONT_CARE' 2)
		('SDL_GPU_LOADOP_LOAD' 0)
		('SDL_GPU_PRESENTMODE_IMMEDIATE' 1)
		('SDL_GPU_PRESENTMODE_MAILBOX' 2)
		('SDL_GPU_PRESENTMODE_VSYNC' 0)
		('SDL_GPU_PRIMITIVETYPE_LINELIST' 2)
		('SDL_GPU_PRIMITIVETYPE_LINESTRIP' 3)
		('SDL_GPU_PRIMITIVETYPE_POINTLIST' 4)
		('SDL_GPU_PRIMITIVETYPE_TRIANGLELIST' 0)
		('SDL_GPU_PRIMITIVETYPE_TRIANGLESTRIP' 1)
		('SDL_GPU_SAMPLERADDRESSMODE_CLAMP_TO_EDGE' 2)
		('SDL_GPU_SAMPLERADDRESSMODE_REPEAT' 0)
		('SDL_GPU_SAMPLERMIPMAPMODE_NEAREST' 0)
		('SDL_GPU_SHADERFORMAT_MSL' 16)
		('SDL_GPU_SHADERFORMAT_SPIRV' 2)
		('SDL_GPU_SHADERSTAGE_FRAGMENT' 1)
		('SDL_GPU_SHADERSTAGE_VERTEX' 0)
		('SDL_GPU_STOREOP_STORE' 0)
		('SDL_GPU_SWAPCHAINCOMPOSITION_SDR' 0)
		('SDL_GPU_TEXTUREFORMAT_B8G8R8A8_UNORM' 12)
		('SDL_GPU_TEXTUREFORMAT_INVALID' 0)
		('SDL_GPU_TEXTUREFORMAT_R8G8B8A8_UNORM' 4)
		('SDL_GPU_TEXTUREFORMAT_R8_UNORM' 2)
		('SDL_GPU_TEXTURETYPE_2D' 0)
		('SDL_GPU_TEXTUREUSAGE_COLOR_TARGET' 2)
		('SDL_GPU_TEXTUREUSAGE_SAMPLER' 1)
		('SDL_GPU_TRANSFERBUFFERUSAGE_DOWNLOAD' 1)
		('SDL_GPU_TRANSFERBUFFERUSAGE_UPLOAD' 0)
		('SDL_GPU_VERTEXELEMENTFORMAT_FLOAT' 9)
		('SDL_GPU_VERTEXELEMENTFORMAT_FLOAT2' 10)
		('SDL_GPU_VERTEXELEMENTFORMAT_FLOAT3' 11)
		('SDL_GPU_VERTEXELEMENTFORMAT_FLOAT4' 12)
		('SDL_GPU_VERTEXELEMENTFORMAT_INT' 1)
		('SDL_GPU_VERTEXELEMENTFORMAT_INVALID' 0)
		('SDL_GPU_VERTEXELEMENTFORMAT_UBYTE4' 16)
		('SDL_GPU_VERTEXELEMENTFORMAT_UBYTE4_NORM' 20)
		('SDL_GPU_VERTEXELEMENTFORMAT_UINT' 5)
		('SDL_GPU_VERTEXINPUTRATE_VERTEX' 0)
		('SDL_HINT_IME_IMPLEMENTED_UI' 'SDL_IME_IMPLEMENTED_UI')
		('SDL_HINT_MAC_SCROLL_MOMENTUM' 'SDL_MAC_SCROLL_MOMENTUM')
		('SDL_HINT_MOUSE_FOCUS_CLICKTHROUGH' 'SDL_MOUSE_FOCUS_CLICKTHROUGH')
		('SDL_HINT_QUIT_ON_LAST_WINDOW_CLOSE' 'SDL_QUIT_ON_LAST_WINDOW_CLOSE')
		('SDL_HINT_WINDOW_ACTIVATE_WHEN_SHOWN' 'SDL_WINDOW_ACTIVATE_WHEN_SHOWN')
		('SDL_INIT_VIDEO' 32)
		('SDL_KMOD_ALT' 768)
		('SDL_KMOD_CTRL' 192)
		('SDL_KMOD_GUI' 3072)
		('SDL_KMOD_SHIFT' 3)
		('SDL_LOG_CATEGORY_APPLICATION' 0)
		('SDL_LOG_PRIORITY_ERROR' 6)
		('SDL_PIXELFORMAT_RGBA32' 376840196)
		('SDL_PROP_GLOBAL_VIDEO_WAYLAND_WL_DISPLAY_POINTER' 'SDL.video.wayland.wl_display')
		('SDL_PROP_WINDOW_CREATE_FLAGS_NUMBER' 'SDL.window.create.flags')
		('SDL_PROP_WINDOW_CREATE_HEIGHT_NUMBER' 'SDL.window.create.height')
		('SDL_PROP_WINDOW_CREATE_TITLE_STRING' 'SDL.window.create.title')
		('SDL_PROP_WINDOW_CREATE_WAYLAND_SURFACE_ROLE_CUSTOM_BOOLEAN' 'SDL.window.create.wayland.surface_role_custom')
		('SDL_PROP_WINDOW_CREATE_WIDTH_NUMBER' 'SDL.window.create.width')
		('SDL_PROP_WINDOW_WAYLAND_SURFACE_POINTER' 'SDL.window.wayland.surface')
		('SDL_SYSTEM_CURSOR_CROSSHAIR' 3)
		('SDL_SYSTEM_CURSOR_DEFAULT' 0)
		('SDL_SYSTEM_CURSOR_EW_RESIZE' 7)
		('SDL_SYSTEM_CURSOR_MOVE' 9)
		('SDL_SYSTEM_CURSOR_NESW_RESIZE' 6)
		('SDL_SYSTEM_CURSOR_NOT_ALLOWED' 10)
		('SDL_SYSTEM_CURSOR_NS_RESIZE' 8)
		('SDL_SYSTEM_CURSOR_NWSE_RESIZE' 5)
		('SDL_SYSTEM_CURSOR_POINTER' 11)
		('SDL_SYSTEM_CURSOR_TEXT' 1)
		('SDL_SYSTEM_CURSOR_WAIT' 2)
		('SDL_WINDOW_BORDERLESS' 16)
		('SDL_WINDOW_HIDDEN' 8)
		('SDL_WINDOW_HIGH_PIXEL_DENSITY' 8192)
		('SDL_WINDOW_MINIMIZED' 64)
		('SDL_WINDOW_NOT_FOCUSABLE' 2147483648)
		('SDL_WINDOW_RESIZABLE' 32)
		('SDL_WINDOW_TRANSPARENT' 1073741824)
		('SEEK_CUR' 1)
		('SEEK_SET' 0)
		('SIGHUP' 1)
		('SIGINT' 2)
		('SIGPIPE' 13)
		('SIGTERM' 15)
		('SIG_DFL' 0)
		('SIG_IGN' 1)
		('SIG_SETMASK' 2)
		('SOCK_STREAM' 1)
		('SOL_SOCKET' 1)
		('SO_ERROR' 4)
		('SO_REUSEADDR' 2)
		('SSL_ERROR_SYSCALL' 5)
		('SSL_ERROR_WANT_READ' 2)
		('SSL_ERROR_WANT_WRITE' 3)
		('SSL_ERROR_ZERO_RETURN' 6)
		('SSL_MODE_ACCEPT_MOVING_WRITE_BUFFER' 2)
		('SSL_MODE_ENABLE_PARTIAL_WRITE' 1)
		('SSL_OP_IGNORE_UNEXPECTED_EOF' 128)
		('SSL_VERIFY_PEER' 1)
		('TCP_NODELAY' 1)
		('TCSANOW' 0)
		('TFD_CLOEXEC' 524288)
		('TIMER_ABSTIME' 1)
		('TIOCSWINSZ' 21524)
		('TLSEXT_NAMETYPE_host_name' 0)
		('WL_MARSHAL_FLAG_DESTROY' 1)
		('WNOHANG' 1)
		('X509_V_OK' 0)
		('X_OK' 1)
		('_SC_NPROCESSORS_ONLN' 84)
		('shaderc_compilation_status_success' 0)
		('shaderc_fragment_shader' 1)
		('shaderc_optimization_level_performance' 2)
		('shaderc_vertex_shader' 0)
	) do: [:pair | macros at: pair first put: pair second]
!
initLinuxExternStructs
	externStructSizes := Dictionary new.
	externStructFields := Dictionary new.
	#(
		('struct addrinfo' 48 (('ai_addr' 24) ('ai_addrlen' 16) ('ai_canonname' 32) ('ai_family' 4) ('ai_flags' 0) ('ai_next' 40) ('ai_protocol' 12) ('ai_socktype' 8)))
		('struct dirent' 280 (('d_name' 19)))
		('struct pollfd' 8 (('events' 4) ('fd' 0) ('revents' 6)))
		('SDL_CommonEvent' 16 (('reserved' 4) ('timestamp' 8) ('type' 0)))
		('SDL_DisplayMode' 40 (('displayID' 0) ('format' 4) ('h' 12) ('pixel_density' 16) ('refresh_rate' 20) ('w' 8)))
		('SDL_Event' 128 (('button' 0) ('common' 0) ('edit' 0) ('key' 0) ('motion' 0) ('padding' 0) ('text' 0) ('type' 0) ('user' 0) ('wheel' 0) ('window' 0)))
		('SDL_FColor' 16 (('a' 12) ('b' 8) ('g' 4) ('r' 0)))
		('SDL_GPUBlitInfo' 96 (('clear_color' 68) ('destination' 32) ('filter' 88) ('flip_mode' 84) ('load_op' 64) ('source' 0)))
		('SDL_GPUBlitRegion' 32 (('h' 28) ('layer_or_depth_plane' 12) ('mip_level' 8) ('texture' 0) ('w' 24) ('x' 16) ('y' 20)))
		('SDL_GPUBufferBinding' 16 (('buffer' 0) ('offset' 8)))
		('SDL_GPUBufferCreateInfo' 12 (('size' 4) ('usage' 0)))
		('SDL_GPUBufferRegion' 16 (('buffer' 0) ('offset' 8) ('size' 12)))
		('SDL_GPUColorTargetBlendState' 32 (('alpha_blend_op' 20) ('color_blend_op' 8) ('color_write_mask' 24) ('dst_alpha_blendfactor' 16) ('dst_color_blendfactor' 4) ('enable_blend' 25) ('src_alpha_blendfactor' 12) ('src_color_blendfactor' 0)))
		('SDL_GPUColorTargetDescription' 36 (('blend_state' 4) ('format' 0)))
		('SDL_GPUColorTargetInfo' 64 (('clear_color' 16) ('layer_or_depth_plane' 12) ('load_op' 32) ('mip_level' 8) ('store_op' 36) ('texture' 0)))
		('SDL_GPUGraphicsPipelineCreateInfo' 168 (('fragment_shader' 8) ('primitive_type' 48) ('rasterizer_state' 52) ('target_info' 136) ('vertex_input_state' 16) ('vertex_shader' 0)))
		('SDL_GPUGraphicsPipelineTargetInfo' 24 (('color_target_descriptions' 0) ('num_color_targets' 8)))
		('SDL_GPURasterizerState' 28 (('cull_mode' 4) ('fill_mode' 0)))
		('SDL_GPUSamplerCreateInfo' 52 (('address_mode_u' 12) ('address_mode_v' 16) ('address_mode_w' 20) ('mag_filter' 4) ('min_filter' 0) ('mipmap_mode' 8)))
		('SDL_GPUShaderCreateInfo' 56 (('code' 8) ('code_size' 0) ('entrypoint' 16) ('format' 24) ('num_samplers' 32) ('num_storage_buffers' 40) ('num_storage_textures' 36) ('num_uniform_buffers' 44) ('stage' 28)))
		('SDL_GPUTextureCreateInfo' 36 (('format' 4) ('height' 16) ('layer_count_or_depth' 20) ('num_levels' 24) ('type' 0) ('usage' 8) ('width' 12)))
		('SDL_GPUTextureRegion' 40 (('d' 36) ('h' 32) ('layer' 12) ('mip_level' 8) ('texture' 0) ('w' 28) ('x' 16) ('y' 20) ('z' 24)))
		('SDL_GPUTextureSamplerBinding' 16 (('sampler' 8) ('texture' 0)))
		('SDL_GPUTextureTransferInfo' 24 (('offset' 8) ('pixels_per_row' 12) ('rows_per_layer' 16) ('transfer_buffer' 0)))
		('SDL_GPUTransferBufferCreateInfo' 12 (('size' 4) ('usage' 0)))
		('SDL_GPUTransferBufferLocation' 16 (('offset' 8) ('transfer_buffer' 0)))
		('SDL_GPUVertexAttribute' 16 (('buffer_slot' 4) ('format' 8) ('location' 0) ('offset' 12)))
		('SDL_GPUVertexBufferDescription' 16 (('input_rate' 8) ('pitch' 4) ('slot' 0)))
		('SDL_GPUVertexInputState' 32 (('num_vertex_attributes' 24) ('num_vertex_buffers' 8) ('vertex_attributes' 16) ('vertex_buffer_descriptions' 0)))
		('SDL_GPUViewport' 24 (('h' 12) ('max_depth' 20) ('min_depth' 16) ('w' 8) ('x' 0) ('y' 4)))
		('SDL_KeyboardEvent' 40 (('down' 36) ('key' 28) ('mod' 32) ('raw' 34) ('repeat' 37) ('reserved' 4) ('scancode' 24) ('timestamp' 8) ('type' 0) ('which' 20) ('windowID' 16)))
		('SDL_MouseButtonEvent' 40 (('button' 24) ('clicks' 26) ('down' 25) ('reserved' 4) ('timestamp' 8) ('type' 0) ('which' 20) ('windowID' 16) ('x' 28) ('y' 32)))
		('SDL_MouseMotionEvent' 48 (('reserved' 4) ('state' 24) ('timestamp' 8) ('type' 0) ('which' 20) ('windowID' 16) ('x' 28) ('y' 32)))
		('SDL_MouseWheelEvent' 56 (('direction' 32) ('mouse_x' 36) ('mouse_y' 40) ('reserved' 4) ('timestamp' 8) ('type' 0) ('which' 20) ('windowID' 16) ('x' 24) ('y' 28)))
		('SDL_Rect' 16 (('h' 12) ('w' 8) ('x' 0) ('y' 4)))
		('SDL_TextEditingEvent' 40 (('length' 36) ('reserved' 4) ('start' 32) ('text' 24) ('timestamp' 8) ('type' 0) ('windowID' 16)))
		('SDL_TextInputEvent' 32 (('reserved' 4) ('text' 24) ('timestamp' 8) ('type' 0) ('windowID' 16)))
		('SDL_UserEvent' 40 (('code' 20) ('data1' 24) ('data2' 32) ('reserved' 4) ('timestamp' 8) ('type' 0) ('windowID' 16)))
		('SDL_WindowEvent' 32 (('data1' 20) ('data2' 24) ('reserved' 4) ('timestamp' 8) ('type' 0) ('windowID' 16)))
		('struct sigaction' 152 (('sa_flags' 136) ('sa_handler' 0) ('sa_mask' 8) ('sa_sigaction' 0)))
		('siginfo_t' 128 (('si_pid' 16) ('si_signo' 0)))
		('struct sockaddr_in' 16 (('sin_family' 0) ('sin_port' 2)))
		('struct sockaddr_in6' 28 (('sin6_family' 0) ('sin6_port' 2)))
		('struct sockaddr_storage' 128 (('ss_family' 0)))
		('struct stat' 144 (('st_mode' 24) ('st_mtim' 88) ('st_size' 48)))
		('struct termios' 60 (('c_iflag' 0)))
		('struct timespec' 16 (('tv_nsec' 8) ('tv_sec' 0)))
		('struct timeval' 16 (('tv_sec' 0) ('tv_usec' 8)))
		('struct winsize' 8 (('ws_col' 2) ('ws_row' 0) ('ws_xpixel' 4) ('ws_ypixel' 6)))
		('pthread_mutex_t' 40 ())
		('pthread_cond_t' 48 ())
		('pthread_attr_t' 56 ())
		('pthread_mutexattr_t' 4 ())
		('pthread_condattr_t' 4 ())
		('struct sockaddr' 16 ())
		('__m128i' 16 ())
		('cpu_set_t' 128 ())
		('struct itimerspec' 32 (('it_interval' 0) ('it_value' 16)))
		('struct wl_interface' 40 (('event_count' 24) ('events' 32) ('method_count' 12) ('methods' 16) ('name' 0) ('version' 8)))
		('struct wl_message' 24 (('name' 0) ('signature' 8) ('types' 16)))
		('sigset_t' 128 ())
	) do: [:spec |
		| map |
		externStructSizes at: (spec at: 1) put: (spec at: 2).
		map := Dictionary new.
		(spec at: 3) do: [:pair | map at: pair first put: pair second].
		externStructFields at: (spec at: 1) put: map]
! !
