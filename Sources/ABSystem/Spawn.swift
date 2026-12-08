#if canImport(Darwin)
internal import Darwin
#elseif canImport(Glibc)
internal import Glibc
#elseif canImport(Musl)
internal import Musl
#else
#error("unsupported platform")
#endif
internal import Foundation
/// Maps a descriptor of this process onto a fixed descriptor number in the child.
public struct DescriptorMapping: Sendable, Equatable {
    public var parent: CInt
    public var child: CInt

    public init(parent: CInt, child: CInt) {
        self.parent = parent
        self.child = child
    }
}

public struct SpawnRequest: Sendable {
    public enum Detachment: Sendable {
        /// The child leads a new process group, so the whole group can be signalled at once.
        case processGroup
        /// The child leads a new session and has no controlling terminal.
        case session
    }

    public var executable: String
    /// Arguments after `argv[0]`.
    public var arguments: [String]
    public var environment: [String: String]
    public var descriptorMap: [DescriptorMapping]
    /// File that receives stdout and stderr (appended). Nil discards both.
    public var outputPath: String?
    public var detachment: Detachment

    public init(
        executable: String,
        arguments: [String],
        environment: [String: String],
        descriptorMap: [DescriptorMapping] = [],
        outputPath: String? = nil,
        detachment: Detachment = .processGroup
    ) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.descriptorMap = descriptorMap
        self.outputPath = outputPath
        self.detachment = detachment
    }
}

#if canImport(Darwin)
private typealias SpawnFileActions = posix_spawn_file_actions_t?
private typealias SpawnAttributes = posix_spawnattr_t?
#else
private typealias SpawnFileActions = posix_spawn_file_actions_t
private typealias SpawnAttributes = posix_spawnattr_t
private typealias AddCloseFromFunction = @convention(c) (UnsafeMutablePointer<SpawnFileActions>, CInt) -> CInt
#endif

public enum ProcessSpawner {
    /// Lowest descriptor number used for the temporary duplicates made before spawning.
    /// It must be above every `DescriptorMapping.child` so the `dup2` actions cannot clobber each other.
    private static let scratchDescriptorFloor: CInt = 64

    /// Starts a child process and returns its pid.
    ///
    /// The child gets `/dev/null` as stdin, stdout/stderr (or `outputPath`), any mapped descriptors,
    /// and nothing else from this process.
    public static func spawn(_ request: SpawnRequest) throws(SystemError) -> Int32 {
        precondition(
            request.descriptorMap.allSatisfy { $0.child >= 0 && $0.child < scratchDescriptorFloor }
                && Set(request.descriptorMap.map(\.child)).count == request.descriptorMap.count,
            "child descriptors must be unique and in 0..<\(scratchDescriptorFloor)"
        )

        // Duplicate every mapped descriptor to a high number first. `dup2(a, b)` with a == b would keep
        // close-on-exec set, and two mappings could otherwise overwrite each other's source.
        var scratch: [CInt] = []
        defer { scratch.forEach(Descriptor.closeQuietly) }
        for mapping in request.descriptorMap {
            let duplicate = fcntl(mapping.parent, F_DUPFD_CLOEXEC, scratchDescriptorFloor)
            guard duplicate >= 0 else { throw .last("fcntl(F_DUPFD_CLOEXEC)") }
            scratch.append(duplicate)
        }

        #if canImport(Darwin)
        var actions: SpawnFileActions = nil
        var attributes: SpawnAttributes = nil
        #else
        var actions = SpawnFileActions()
        var attributes = SpawnAttributes()
        #endif

        try check(posix_spawn_file_actions_init(&actions), "posix_spawn_file_actions_init")
        defer { posix_spawn_file_actions_destroy(&actions) }
        try check(posix_spawnattr_init(&attributes), "posix_spawnattr_init")
        defer { posix_spawnattr_destroy(&attributes) }

        try addFileActions(&actions, request: request, scratch: scratch)
        try configureAttributes(&attributes, detachment: request.detachment)

        let argv = makeCStringArray([request.executable] + request.arguments)
        let envp = makeCStringArray(request.environment.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" })
        defer {
            freeCStringArray(argv)
            freeCStringArray(envp)
        }

        var pid: pid_t = 0
        try check(
            posix_spawn(&pid, request.executable, &actions, &attributes, argv, envp),
            "posix_spawn(\(request.executable))"
        )
        return pid
    }

    private static func addFileActions(
        _ actions: inout SpawnFileActions,
        request: SpawnRequest,
        scratch: [CInt]
    ) throws(SystemError) {
        let mappedChildren = Set(request.descriptorMap.map(\.child))
        if !mappedChildren.contains(0) {
            try check(
                posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0),
                "posix_spawn_file_actions_addopen(stdin)"
            )
        }
        if !mappedChildren.contains(1) {
            try check(
                posix_spawn_file_actions_addopen(
                    &actions, 1, request.outputPath ?? "/dev/null", O_WRONLY | O_CREAT | O_APPEND, 0o600),
                "posix_spawn_file_actions_addopen(stdout)"
            )
        }
        for (mapping, duplicate) in zip(request.descriptorMap, scratch) {
            try check(
                posix_spawn_file_actions_adddup2(&actions, duplicate, mapping.child),
                "posix_spawn_file_actions_adddup2"
            )
        }
        if !mappedChildren.contains(2) {
            try check(posix_spawn_file_actions_adddup2(&actions, 1, 2), "posix_spawn_file_actions_adddup2(stderr)")
        }
        #if !canImport(Darwin)
        try closeUnmappedDescriptors(&actions, mappedChildren: mappedChildren)
        #endif
    }

    #if !canImport(Darwin)
    /// Gives Linux and other POSIX systems the same contract as Darwin's `POSIX_SPAWN_CLOEXEC_DEFAULT`:
    /// every inherited descriptor >= 3 that was not explicitly mapped into the child is closed.
    private static func closeUnmappedDescriptors(
        _ actions: inout SpawnFileActions,
        mappedChildren: Set<CInt>
    ) throws(SystemError) {
        let firstClosed = (mappedChildren.filter { $0 >= 3 }.max() ?? 2) + 1
        for fd in 3..<firstClosed where !mappedChildren.contains(fd) {
            try forceCloseSlot(&actions, fd: fd)
        }
        if try closeDescriptorsFrom(&actions, lowerBound: firstClosed) {
            return
        }
        for fd in openInheritableDescriptors(from: firstClosed) {
            try forceCloseSlot(&actions, fd: fd)
        }
    }

    /// Overwrites `fd` with stdin (`/dev/null`) and closes it so an unopened or concurrently closed
    /// descriptor slot never causes `posix_spawn` to fail with `EBADF`.
    private static func forceCloseSlot(_ actions: inout SpawnFileActions, fd: CInt) throws(SystemError) {
        try check(posix_spawn_file_actions_adddup2(&actions, 0, fd), "posix_spawn_file_actions_adddup2(close)")
        try check(posix_spawn_file_actions_addclose(&actions, fd), "posix_spawn_file_actions_addclose")
    }

    private static func closeDescriptorsFrom(
        _ actions: inout SpawnFileActions,
        lowerBound: CInt
    ) throws(SystemError) -> Bool {
        guard let handle = dlopen(nil, RTLD_NOW) else { return false }
        defer { _ = dlclose(handle) }
        guard let symbol = dlsym(handle, "posix_spawn_file_actions_addclosefrom_np") else { return false }
        let addCloseFrom = unsafeBitCast(symbol, to: AddCloseFromFunction.self)
        try check(addCloseFrom(&actions, lowerBound), "posix_spawn_file_actions_addclosefrom_np")
        return true
    }

    private static func openInheritableDescriptors(from lowerBound: CInt) -> [CInt] {
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: "/proc/self/fd") else {
            return (lowerBound..<1024).filter(isInheritableDescriptor)
        }
        return entries.compactMap(CInt.init).filter { $0 >= lowerBound && isInheritableDescriptor($0) }.sorted()
    }

    private static func isInheritableDescriptor(_ fd: CInt) -> Bool {
        let flags = fcntl(fd, F_GETFD)
        return flags >= 0 && (flags & FD_CLOEXEC) == 0
    }
    #endif

    private static func configureAttributes(
        _ attributes: inout SpawnAttributes,
        detachment: SpawnRequest.Detachment
    ) throws(SystemError) {
        // The child starts with default signal dispositions and an empty mask, whatever this process set up.
        var allSignals = sigset_t()
        var noSignals = sigset_t()
        sigfillset(&allSignals)
        sigemptyset(&noSignals)
        try check(posix_spawnattr_setsigdefault(&attributes, &allSignals), "posix_spawnattr_setsigdefault")
        try check(posix_spawnattr_setsigmask(&attributes, &noSignals), "posix_spawnattr_setsigmask")

        var flags = Int32(POSIX_SPAWN_SETSIGDEF) | Int32(POSIX_SPAWN_SETSIGMASK)
        switch detachment {
        case .processGroup:
            flags |= Int32(POSIX_SPAWN_SETPGROUP)
            try check(posix_spawnattr_setpgroup(&attributes, 0), "posix_spawnattr_setpgroup")
        case .session:
            #if canImport(Glibc)
            // glibc (<spawn.h> >= 2.26) gates POSIX_SPAWN_SETSID (0x80) behind _GNU_SOURCE.
            flags |= 0x80
            #else
            flags |= Int32(POSIX_SPAWN_SETSID)
            #endif
        }
        #if canImport(Darwin)
        // Close every descriptor that the file actions did not create.
        flags |= Int32(POSIX_SPAWN_CLOEXEC_DEFAULT)
        #endif
        try check(posix_spawnattr_setflags(&attributes, Int16(flags)), "posix_spawnattr_setflags")
    }

    private static func check(_ code: Int32, _ function: String) throws(SystemError) {
        guard code == 0 else { throw SystemError(function: function, code: code) }
    }

    private static func makeCStringArray(_ strings: [String]) -> UnsafeMutablePointer<UnsafeMutablePointer<CChar>?> {
        let array = UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>.allocate(capacity: strings.count + 1)
        for (index, string) in strings.enumerated() {
            array[index] = strdup(string)
        }
        array[strings.count] = nil
        return array
    }

    private static func freeCStringArray(_ array: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) {
        var index = 0
        while let entry = array[index] {
            free(entry)
            index += 1
        }
        array.deallocate()
    }
}
