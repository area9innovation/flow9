#include "ByteCodeRunner.h"
#include <string.h>
#include "GarbageCollector.h"
#include "NativeProgram.h"

#ifdef FLOW_JIT
#include "JitProgram.h"
#endif

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include <math.h>
#include <string.h>
#include <assert.h>
#include <errno.h>
#include <limits.h>
#if !defined(_MSC_VER) && !defined(__MINGW32__)
#include <alloca.h>
#endif

#include <iomanip>
#include <sstream>

#ifdef FLOW_MMAP_HEAP
#ifdef _WIN32
#include "win_mman.h"
#else
#include <sys/mman.h>
#include <sys/stat.h>
#endif
#endif

#ifdef FLOW_QT_BACKEND
#include <QDir>
#include <QTemporaryFile>
#include <QUrlQuery>
#endif

// in case 'usleep' is undefined during compile
// #include <unistd.h>

using std::stringstream;

StackSlot flowgen_common::error_stub_slot = StackSlot::MakeVoid();

/* !!OBSOLETE!! Memory representation:
    *
    *              0    ----------------------------------------------------------------------
    *                   bytecode
    * callStackStart    ----------------------------------------------------------------------
    *                   CallStack : [return address and framepointers: int]
    *                       ....
    *
    *
    *                       ....
    *                   Closure stack : [address to free variables on the heap: int]
    * dataStackStart    ----------------------------------------------------------------------
    *                   Data stack : [ tagged value ]
    *                       .....
    *
    *
    * heapStart         ----------------------------------------------------------------------
    *                   Heap 1 : length, data (except for references which are always stackslot)
    *                       .....
    *
    *
    *                   --- half heap
    *
    *
    *                       .....
    *                   Heap 2 : length, data
    * heapEnd           ----------------------------------------------------------------------
*/

#if defined(ANDROID) || defined(IOS)
    unsigned int EPHEMERAL_HEAP_SIZE = 2*1024*1024;
    unsigned int MAX_EPHEMERAL_ALLOC = 32*1024;
#else
    unsigned int EPHEMERAL_HEAP_SIZE = 128*1024*1024;
    unsigned int MAX_EPHEMERAL_ALLOC = 1*1024*1024;
#endif


#ifndef MIN
    #define MIN(X,Y) ((X) < (Y) ? (X) : (Y))
#endif

std::uniform_real_distribution<double> ByteCodeRunner::random_dist = std::uniform_real_distribution<double>(0.0, 1.0);
std::mt19937 ByteCodeRunner::random_gen = std::mt19937(std::random_device{}()); // Standard mersenne_twister_engine seeded with random device

ByteCodeRunner::ByteCodeRunner() :
     flow_out(std::cout.rdbuf()), flow_err(std::cerr.rdbuf())
{
    initStructures();
}

ByteCodeRunner::ByteCodeRunner(const char *bytecode_buffer, int bytecode_length) :
     flow_out(std::cout.rdbuf()), flow_err(std::cerr.rdbuf())
{
    initStructures();
    Init(bytecode_buffer, bytecode_length);
}

ByteCodeRunner::ByteCodeRunner(std::string bytecode_file) :
     flow_out(std::cout.rdbuf()), flow_err(std::cerr.rdbuf())
{
    initStructures();
    Init(bytecode_file);
}

#ifndef _WIN32
struct tm ByteCodeRunner::tzOffsetInfo;
#endif

/*
 * Initialization of fields upon object construction.
 */
void ByteCodeRunner::initStructures() {
    initializationComplete = false;
    ProfileStream = NULL;
#ifdef FLOW_TIME_PROFILING
#ifdef FLOW_PTHREAD
    ProfileClock = 0;
    pthread_mutex_init(&ProfileClockMutex, NULL);
#else
    ProfileClock = NULL;
    ProfileClockMutex = NULL;
#endif
#endif

#ifdef DEBUG_FLOW
    NotifyStubs = true;
#else
    NotifyStubs = false;
#endif

#ifdef FLOW_DEBUGGER
    DebuggerPtr = NULL;
#endif

#if defined(FLOW_TIME_PROFILING) || defined(FLOW_DEBUGGER)
    ProfileTimeCount = 0;
#endif

#ifdef FLOW_MMAP_HEAP
    MapStringPtr = MakeFlowPtr(align_down(MAX_MEMORY_SIZE, MemoryArea::page_size()));
    MapAreaBase = MakeFlowPtr(MAX_HEAP_SIZE);
#endif

#ifndef _WIN32
    time_t now = time(NULL);
    localtime_r(&now, &ByteCodeRunner::tzOffsetInfo);
#endif

    ExtDbgInfo = NULL;

    NativeReturnInsn = MakeFlowPtr(0);
    Memory.SetSize(0);
    Code.SetBuffer(NULL, 0, 0);

    DataStack.allocate(MAX_DATA_STACK + MemoryArea::page_size()/sizeof(StackSlot));
    NumFrozenDataStack = 0;

    DeferredQueueLockCount = 0;
    DeferredQueueTimeout = -1.0;

    NumFullGCs = 0;
    FramePointer = LocalEnd = 0;
    closurepointer = MakeFlowPtr(0);
    NativeCallDepth = 0;

#ifdef FLOW_JIT
    JitCallFrame = NULL;
#endif

#ifdef FLOW_GARBAGE_PROFILING
    LastDumpID = 0;
#endif

    LastError = NoError;
    Program = NULL;
#ifdef FLOW_JIT
    JitProgram = NULL;
#endif
    is_raw_bytecode = false;

#define STRUCT(name,size) KnownStructTable[#name] = T_KnownStructTableItem(& name ## StructId, size);
    FLOW_KNOWN_STRUCTS
#undef STRUCT

#ifdef FLOW_NATIVE_OVERRIDES
#define OVERRIDE(name,args) NativeOverrides[#name] = T_NativeOverridesItem(override_##name,args);
    FLOW_NATIVE_OVERRIDES
#undef OVERRIDE
#endif
}

void ByteCodeRunner::Init(std::string bytecode_file) {
    has_interpreter_code = true;
    initializationComplete = false;
    if (!bytecode_file.empty())
        DoInit(bytecode_file.c_str(), 0, true);
    else
        DoInit(NULL, FlowPtrToInt(getLastCodeAddress()), false);

    BytecodeFilename = bytecode_file;
    initializationComplete = !IsErrorReported();
}

void ByteCodeRunner::Init(const char *bytecode_buffer, int bytecode_length)
{
    has_interpreter_code = true;
    initializationComplete = false;
    DoInit(bytecode_buffer, bytecode_length, false);
    if (IsErrorReported())
        return;
    is_raw_bytecode = true;
    initializationComplete = true;
}

void ByteCodeRunner::Init(NativeProgram *program)
{
    has_interpreter_code = false;
    initializationComplete = false;
    assert(program->owner == NULL || program->owner == this);

    int length = 0;
    const char *bytecode = program->getByteCode(&length);

    DoInit(bytecode, length, false);
    if (IsErrorReported())
        return;

    program->owner = this;
    Program = program;
    Program->onRunnerAttach();
    initializationComplete = true;
}

#ifdef FLOW_JIT
void ByteCodeRunner::Init(FlowJitProgram *program)
{
    has_interpreter_code = false;
    initializationComplete = false;
    program->InitRunner(this);
    if (IsErrorReported())
        return;

    JitProgram = program;
    initializationComplete = true;
}
#endif

void ByteCodeRunner::ReloadBytecode()
{
    bool is_raw = is_raw_bytecode;
    std::string filename = BytecodeFilename;

    if (Program)
    {
        Init(Program);
    }
#ifdef FLOW_JIT
    else if (JitProgram)
    {
        Init(JitProgram);
    }
#endif
    else if (is_raw)
    {
        StopProfiling(); // Remove pending coverage traps before copying the image.
#ifdef FLOW_DEBUGGER
        for (std::map<FlowPtr, OpCode>::iterator it = BreakpointOpcodeBackup.begin();
             it != BreakpointOpcodeBackup.end(); ++it)
            Memory.SetByte(it->first, it->second);
        BreakpointOpcodeBackup.clear();
#endif
        unsigned size = Code.GetSize() - 1;
        std::string buffer(Memory.GetRawPointer(MakeFlowPtr(0), size, false), size);
        Init(buffer.data(), buffer.size());
    }
    else
    {
        Init(filename);
    }
}

// Prepare space for the code and CLast; load file input before installing any runner state.
int ByteCodeRunner::PrepareBytecode(const char *filename, int64_t length, bool &mapped)
{
    auto fail = [&](const char *message, int error) {
        // No executable bytecode is installed yet; don't disassemble an opcode.
        LastError = InvalidArgument;
        LastErrorDescr = message;
        LastErrorInfo = filename ? filename : "";
        if (error)
            LastErrorInfo += std::string(": ") + strerror(error);
        flow_err << LastErrorDescr << " " << LastErrorInfo << endl;
        return 0;
    };

    auto close_file = [](FILE *f) { fclose(f); };
    std::unique_ptr<FILE, decltype(close_file)> file(NULL, close_file);
    if (filename)
    {
        file.reset(fopen(filename, "rb"));
        if (!file)
            return fail("Could not open bytecode file:", errno);
        length = ReadFileLength(file.get());
        if (length < 0)
            return fail("Could not determine bytecode file size:", errno);
    }

    // Leave space for CLast, alignment, and the maximum heap before narrowing.
    const uint64_t limit = align_down(MAX_MEMORY_SIZE, Memory.PageSize());
    const uint64_t heap = MAX_HEAP_SIZE;
    const unsigned initial_heap = std::min(MIN_HEAP_SIZE, MAX_HEAP_SIZE);
    if (!initial_heap || initial_heap / 2 < EPHEMERAL_HEAP_SIZE ||
        initial_heap % 8 || MAX_HEAP_SIZE % 8) {
        return fail("Heap limits must allow two aligned semispaces:", 0);
    }
    if (length < 0 || length >= INT_MAX || heap > limit ||
        uint64_t(length) + 1 > align_down(limit - heap, Memory.PageSize())) {
        return fail("Bytecode size exceeds the runner limit:", 0);
    }

    const int bytecode_length = int(length) + 1;
    mapped = false;
    if (file && length > 0) {
        Memory.SetSize(bytecode_length);
        mapped = Memory.MapFile(MakeFlowPtr(0), length, file.get(), 0, true);
        if (!mapped) {
            char *p = Memory.GetRawPointer(MakeFlowPtr(0), length, true);
            if (fread(p, 1, length, file.get()) != size_t(length)) {
                Memory.SetSize(0);
                return fail("Could not read complete bytecode file:", ferror(file.get()) ? errno : 0);
            }
        }
    }

    return bytecode_length;
}

/*
 * Initializes runner for executing given bytecode.
 *
 * Compiled C++ and JIT also provide a dummy 'bytecode' buffer
 * in order to load string constants into the flow memory area.
 */
void ByteCodeRunner::DoInit(const char *bytecode_buffer_or_fn, int bytecode_length, bool from_file)
{
    static_assert(sizeof(int) == 4 && sizeof(FlowPtr) == 4 && sizeof(StackSlot) == STACK_SLOT_SIZE,
                  "Platform violates data type size assumptions");
    Reset(false);

    int CodePosition = 0;
    FlowPtr CodeStart = MakeFlowPtr(CodePosition);
    bool code_mapped;
    bytecode_length = PrepareBytecode(from_file ? bytecode_buffer_or_fn : NULL, bytecode_length, code_mapped);
    if (!bytecode_length)
        return;

    // Call stack: starts right after the code, aligned up to 4 bytes
    HeapStart = MakeFlowPtr(bytecode_length);
    if (code_mapped)
        HeapStart = FlowPtrAlignUp(HeapStart, Memory.PageSize());
    else
        HeapStart = FlowPtrAlignUp(HeapStart, 4);

    const unsigned initial_heap = std::min(MIN_HEAP_SIZE, MAX_HEAP_SIZE);
    HeapEnd = MakeFlowPtr(FlowPtrToInt(HeapStart) + initial_heap);

#ifdef FLOW_MMAP_HEAP
    MapStringPtr = MakeFlowPtr(align_down(MAX_MEMORY_SIZE, MemoryArea::page_size()));
    MapAreaBase = FlowPtrAlignUp(MakeFlowPtr(FlowPtrToInt(HeapStart) + MAX_HEAP_SIZE), Memory.PageSize());
#endif

    Memory.SetSize(FlowPtrToInt(HeapEnd));
    if (!from_file && bytecode_buffer_or_fn != NULL)
        Memory.SetBytes(CodeStart, bytecode_buffer_or_fn, bytecode_length-1);

    // putting an artificial instruction in place
    Memory.SetByte(CodeStart + bytecode_length - 1, char(CLast));

    // initializing code memory
    Code.SetBuffer(Memory.GetRawPointer(MakeFlowPtr(0), bytecode_length, false), CodePosition, bytecode_length);

    NativeReturnInsn = getLastCodeAddress() - 1;

    // A first growth smaller than a doubling can copy safely from the low half.
    UpdateHeapLimits(initial_heap <= MAX_HEAP_SIZE / 2 || initial_heap == MAX_HEAP_SIZE);
    RefWriteMask.clear();
    SlotWriteSet.clear();
#ifdef FLOW_COMPACT_STRUCTS
    StructWriteSet.clear();
#endif

    NextRefId = 0;
    NextGCTag = GarbageCollector::MAX_SPECIAL_TAG+1;

    FramePointer = LocalEnd = 0;
    closurepointer = MakeFlowPtr(0);

#ifdef FLOW_INSTRUCTION_PROFILING
    InstructionCount = 0;
    ProfileICBarrier = 0;
    ProfileICStep = 0;
    ProfileCodeCoverage = false;
    CoverageCodeBackup.clear();
    ProfileMemBarrier = MakeFlowPtr(0);
    ProfileMemStep = 0;
#ifdef FLOW_GARBAGE_PROFILING
    DoProfileGarbage = false;
    ProfileHeapObjects.clear();
#endif
#endif

#ifdef FLOW_TIME_PROFILING
    ProfileTimeStep = 0;
#endif

#if defined(FLOW_TIME_PROFILING) || defined(FLOW_DEBUGGER)
    ProfileTimeCount = 0;
#endif

    LastInstructionPtr = MakeFlowPtr(0);
    LastError = NoError;
    LastErrorDescr = LastErrorInfo = std::string();

#ifdef FLOW_DEBUGGER
    ImpersonateInsn = MakeFlowPtr(0);
    if (DebuggerPtr)
        DebuggerPtr->onRunnerInit();
#endif
}

void ByteCodeRunner::StopProfiling()
{
#ifdef FLOW_TIME_PROFILING
    // Stop time profiling
    if (ProfileClock) {
        ProfileTimeStep = 0;
#ifndef FLOW_PTHREAD
        if (ProfileClock->wait(500)) {
            delete ProfileClock;
            delete ProfileClockMutex;
        }
        ProfileClock = NULL;
        ProfileClockMutex = NULL;
#endif
    }
#endif

    // Close profile output
    if (ProfileStream) {
        fclose(ProfileStream);
        ProfileStream = NULL;
    }

#ifdef FLOW_GARBAGE_PROFILING
    LastDumpID = 0;
    DoProfileGarbage = false;
    ProfileHeapObjects.clear();
#endif

#ifdef FLOW_INSTRUCTION_PROFILING
    InstructionCount = 0;
    ProfileICBarrier = 0;
    ProfileICStep = 0;
    // Unvisited instructions may still carry a trap when profiling stops.
    for (size_t i = 0; i < CoverageCodeBackup.size(); ++i)
        if (InstructionStarts[i]) SetCoverageOpcode(MakeFlowPtr(i), OpCode(CoverageCodeBackup[i]));
    ProfileCodeCoverage = false;
    CoverageCodeBackup.clear();
    ProfileMemBarrier = MakeFlowPtr(0);
    ProfileMemStep = 0;
#endif

#ifdef FLOW_TIME_PROFILING
    ProfileTimeStep = 0;
#endif

#if defined(FLOW_TIME_PROFILING) || defined(FLOW_DEBUGGER)
    ProfileTimeCount = 0;
#endif
}

/*
 * Reset runner state before its deallocation, or to prepare for executing new code.
 */
void ByteCodeRunner::Reset(bool inDestructor)
{
    StopProfiling();

#ifdef FLOW_DEBUGGER
    BreakpointOpcodeBackup.clear();
    DbgInsnTrap = DbgCallTrap = DbgReturnTrap = false;
    if (DebuggerPtr)
        DebuggerPtr->onRunnerReset();
    ImpersonateInsn = MakeFlowPtr(0);
#endif

    is_raw_bytecode = false;
    BytecodeFilename.clear();

    if (Program)
    {
        Program->onRunnerDetach();
        Program->owner = NULL;
        Program = NULL;
    }

#ifdef FLOW_JIT
    if (JitProgram)
    {
        JitProgram->ResetRunner(this);
        JitProgram = NULL;
    }
#endif

    // Free native values
    NumFrozenNativeFNs = 0;
#ifdef FLOW_COMPACT_STRUCTS
    NumCompactNativeFNs = 0;
#endif
    DeleteDeadNativeVals(T_LiveTable(), 0);
    DeleteDeadNativeFuns(T_LiveTable());
    NativeValues.clear();
    Natives.clear();
    ConstClosureCache.clear();
    NextNativeIdx = NativeGCGenBarrier = 0;
    NativeValueBudget = 1000;

    DataStack.readonly(NumFrozenDataStack, false);
    NumFrozenDataStack = 0;

#ifdef FLOW_JIT
    JitFuncs.clear();
    JitCallFrame = NULL;
#endif

    LastInstructionPtr = MakeFlowPtr(0);

    // Free structure definition records
    StructDefs.clear();
    StructSizes.clear();
    StructNameIds.clear();
    FieldRefIds.clear();

#ifdef FLOW_COMPACT_STRUCTS
    for (size_t i = 0; i < AutoStructFields.size(); i++)
        delete[] AutoStructFields[i];
    AutoStructFields.clear();
    for (size_t i = 0; i < AutoStructGCFields.size(); i++)
        delete[] AutoStructGCFields[i];
    AutoStructGCFields.clear();
#endif

    // Clear cached ids
    for (T_KnownStructTable::iterator it = KnownStructTable.begin(); it != KnownStructTable.end(); ++it)
        *it->second.first = -1;

    // Free debug data
    DebugFnInfo.clear();
    DebugFnList.clear();

    // Empty other tables
    NativeRoots.clear();
    LegacyFileBytes.clear();
    nNativeRoots = 0;

    Toplevel.clear();
    DataStack.clear();
    CallStack.clear();
    NativeCallDepth = 0;

    DeferredActionQueue.clear();

    NumFullGCs = 0;
    FramePointer = LocalEnd = 0;
    std::vector<bool>().swap(InstructionStarts);
    closurepointer = MakeFlowPtr(0);

#ifdef FLOW_MMAP_HEAP
    MappedAreas.clear();
    MappedFiles.clear();
    LegacyMappedFiles.clear();
#endif

    // Reset hosts. This is done last, so that stuff
    // like native value tables & roots is ready for use.
    T_NativeHosts::iterator it;;
    for (it = NativeHosts.begin(); it != NativeHosts.end(); ++it)
        (*it)->OnRunnerReset(inDestructor);

    Memory.SetSize(0);
    Memory.DecommitRange(MakeFlowPtr(0), MakeFlowPtr(MAX_MEMORY_SIZE));
    Code.SetPosition(MakeFlowPtr(0));
    Code.SetBuffer(NULL,0,0);
    NativeReturnInsn = CodeStartPtr();
}

ByteCodeRunner::~ByteCodeRunner()
{
    Reset(true);
#ifdef FLOW_TIME_PROFILING
#ifdef FLOW_PTHREAD
    pthread_mutex_destroy(&ProfileClockMutex);
#endif
#endif
}

#ifdef FLOW_QT_BACKEND
void ByteCodeRunner::setUrl(QUrl url)
{
    UrlString = qt2unicode(url.toString());
    UrlParameters.clear();

    typedef QPair<QString, QString> IX;
    foreach(IX item, QUrlQuery(url.query()).queryItems())
        UrlParameters[qt2unicode(item.first)] = qt2unicode(QUrl::fromPercentEncoding(item.second.toUtf8()));
}

void ByteCodeRunner::setUrlParameter(QString key, QString value) {
    UrlParameters[qt2unicode(key)] = qt2unicode(value);
}

#endif

void ByteCodeRunner::SetExtendedDebugInfo(ExtendedDebugInfo *dinfo)
{
    ExtDbgInfo = dinfo;
}

HeapLimits ByteCodeRunner::GetHeapLimits(bool high)
{
    unsigned size = FlowPtrToInt(HeapEnd) - FlowPtrToInt(HeapStart);
    FlowPtr m = HeapStart + size / 2;
    HeapLimits ret;
    ret.Start = high ? HeapEnd : m;
    ret.Bound = high ? m : HeapStart;
    ret.Ephemeral = ret.Bound + EPHEMERAL_HEAP_SIZE;
    return ret;
}

void ByteCodeRunner::UpdateHeapLimits(bool high)
{
    highHeap = high;
    HeapLimits hl = GetHeapLimits(highHeap);
    hp = hl.Ephemeral;
    hpbound = hl.Bound;
    hp_ref_base = hp_ref_end = hl.Ephemeral;
    hp_big_end = hp_big_pos = hl.Start;
}

/*
 * Clear tables used for tracking writes to objects in the old generation.
 */
void ByteCodeRunner::ResetRefMask(FlowPtr ref_end, FlowPtr big_pos)
{
    hp_ref_end = ref_end;
    hp_big_pos = big_pos;
    RefWriteMask.clear();
    SlotWriteSet.clear();
#ifdef FLOW_COMPACT_STRUCTS
    StructWriteSet.clear();
#endif
    int rcount = (hp_ref_end-hp_ref_base)/sizeof(FlowHeapRef);
    RefWriteMask.resize((rcount+REF_MASK_STEP-1)/REF_MASK_STEP);
}

const char *FlowInstruction::OpCode2String(OpCode opcode)
{
    switch (opcode)
    {
    case CVoid: return "Void";
    case CBool: return "Bool";
    case CInt: return "Int";
    case CDouble: return "Double";
    case CString: return "String";
    case CArray: return "Array";
    case CStruct: return "Struct";
    case CSetLocal: return "SetLocal";
    case CGetLocal: return "GetLocal";
    case CGetGlobal: return "GetGlobal";
    case CReturn: return "Return";
    case CPop: return "Pop";
    case CGoto: return "Goto";
    case CCodePointer: return "CodePointer";
    case CCall: return "Call";
    case CNotImplemented: return "NotImplemented";
    case CIfFalse: return "IfFalse";
    case CNot: return "Not";
    case CNegate: return "Negate";
    case CMultiply:  return "Multiply";
    case CDivide: return "Divide";
    case CModulo: return "Modulo";
    case CPlus: return "Plus";
    case CMinus: return "Minus";
    case CEqual: return "Equal";
    case CLessThan: return "LessThan";
    case CLessEqual: return "LessEqual";
    case CNativeFn: return "NativeFn";
    case COptionalNativeFn: return "OptionalNativeFn";
    case CArrayGet: return "ArrayGet";
    case CReserveLocals: return "ReserveLocals";
    case CRefTo: return "RefTo";
    case CDeref: return "Deref";
    case CSetRef: return "SetRef";
    case CInt2Double: return "Int2Double";
    case CInt2String: return "Int2String";
    case CDouble2Int: return "Double2Int";
    case CDouble2String: return "Double2String";
    case CField: return "Field";
    case CFieldName: return "FieldName";
    case CStructDef: return "StructDef";
    case CGetFreeVar:return "GetFreeVar";
    case CDebugInfo: return "DebugInfo";
    case CClosureReturn: return "ClosureReturn";
    case CClosurePointer: return "ClosurePointer";
    case CSwitch: return "Switch";
    case CUncaughtSwitch: return "UncaughtSwitch";
    case CTailCall: return "TailCall";
    case CPlusString: return "PlusString";
    case CPlusInt: return "PlusInt";
    case CMinusInt: return "MinusInt";
    case CNegateInt: return "NegateInt";
    case CMultiplyInt: return "MultiplyInt";
    case CDivideInt: return "DivideInt";
    case CModuloInt: return "ModuloInt";
    case CSimpleSwitch: return "SimpleSwitch";
    case CWString: return "WString";
    case CLast: return "Last";
    case CBreakpoint: return "<BREAKPOINT>";
    case CTypedArray: return "TypedArray";
    case CTypedStruct: return "TypedStruct";
    case CTypedRefTo: return "TypedRefTo";
    case CSetMutable: return "SetMutable";
    case CSetMutableName: return "SetMutableName";
    case CCodeCoverageTrap: return "<COVERAGE-TRAP>";
    }

    return "Unknown";
}

/*
 * Import structure definitions from a flow to C++ compiled program.
 */
bool NativeProgram::InitStructTable(const StructSpec *in, unsigned count)
{
    assert(owner->StructDefs.empty());

    owner->StructDefs.reserve(count);
    owner->StructSizes.reserve(count);

    for (unsigned i = 0; i < count; i++)
    {
        StructDef sd;
        sd.Name = in[i].name;
        sd.NameU = parseUtf8(in[i].name);

        unsigned n = in[i].num_fields;
        const int *ptype = in[i].field_type_info;

        sd.FieldsCount = n;
        sd.CompareIdx = in[i].compare_idx;
        sd.IsMutable.resize(n);

        for (unsigned j = 0; j < n; ++j)
        {
            sd.FieldNames.push_back(in[i].field_names[j]);
            sd.FieldTypes.push_back(std::vector<FieldType>());

            for(;;) {
                int tv = *ptype++;
                if (tv == FTMutable) {
                    sd.IsMutable[j] = true;
                    continue;
                }
                if (tv == -1) break;
                sd.FieldTypes.back().push_back((FieldType)tv);
            }
        }

#ifdef FLOW_COMPACT_STRUCTS
        sd.ByteSize = in[i].byte_size;
        sd.EmptyPtr = MakeFlowPtr(in[i].empty_addr);
        sd.FieldDefs = in[i].field_defs;
        sd.GCFieldCount = in[i].num_gcdefs;
        sd.FieldGCDefs = in[i].field_gcdefs;
#endif

        owner->RegisterStructDef(i, sd);
    }

    return true;
}

/*
 * Import a struct definition from the relevant opcode.
 */
void ByteCodeRunner::RegisterStructDef(unsigned id, const StructDef &sd)
{
    if (unsigned(id) >= StructDefs.size()) {
        unsigned csz = StructDefs.size();

        StructDefs.resize(id+1);
        StructSizes.resize(id+1);

        memset(&StructSizes[csz], 0, sizeof(unsigned)*(StructSizes.size()-csz));
    }

    StructDefs[id] = sd;
    StructDefs[id].StructId = id;
    StructSizes[id] = sd.FieldsCount;
    StructNameIds[sd.Name] = id;

#ifdef FLOW_COMPACT_STRUCTS
    StructDef &def = StructDefs[id];

    if (!def.FieldDefs && def.FieldsCount > 0)
    {
        FlowStructFieldDef *fdefs =  new FlowStructFieldDef[def.FieldsCount];
        AutoStructFields.push_back(fdefs);

        std::vector<FlowStructFieldGCDef> gcdefs;
        int offset = 4;

        static const FlowStructFieldDef def_bool = FLOW_FIELD_DEF(bool, 0);
        static const FlowStructFieldDef def_int = FLOW_FIELD_DEF(int, 0);
        static const FlowStructFieldDef def_double = FLOW_FIELD_DEF(double, 0);
        static const FlowStructFieldDef def_string = FLOW_FIELD_DEF(string, 0);
        static const FlowStructFieldGCDef gcdef_string = FLOW_FIELD_GC_DEF(string, 0);
        static const FlowStructFieldDef def_array = FLOW_FIELD_DEF(array, 0);
        static const FlowStructFieldGCDef gcdef_array = FLOW_FIELD_GC_DEF(array, 0);
        static const FlowStructFieldDef def_ref = FLOW_FIELD_DEF(ref, 0);
        static const FlowStructFieldGCDef gcdef_ref = FLOW_FIELD_GC_DEF(ref, 0);
        static const FlowStructFieldDef def_struct = FLOW_FIELD_DEF(struct, 0);
        static const FlowStructFieldGCDef gcdef_struct = FLOW_FIELD_GC_DEF(struct, 0);
        static const FlowStructFieldDef def_slot = FLOW_FIELD_DEF(slot, 0);
        static const FlowStructFieldGCDef gcdef_slot = FLOW_FIELD_GC_DEF(slot, 0);

        for (int i = 0; i < def.FieldsCount; i++)
        {
            fdefs[i].offset = offset;

            bool has_gc = true;
            FlowStructFieldGCDef gcdef;
            unsigned size = 4;

            switch (def.FieldTypes[i][0]) {
            case FTBool:
                fdefs[i] = def_bool;
                has_gc = false;
                break;
            case FTInt:
                fdefs[i] = def_int;
                has_gc = false;
                break;
            case FTDouble:
                size = sizeof(double);
                fdefs[i] = def_double;
                has_gc = false;
                break;
            case FTString:
                size = sizeof(FlowStructString);
                fdefs[i] = def_string;
                gcdef = gcdef_string;
                break;
            case FTArray:
            case FTTypedArray:
                size = sizeof(FlowStructArray);
                fdefs[i] = def_array;
                gcdef = gcdef_array;
                break;
            case FTRefTo:
            case FTTypedRefTo:
                size = sizeof(FlowStructRef);
                fdefs[i] = def_ref;
                gcdef = gcdef_ref;
                break;
            case FTStruct:
            case FTTypedStruct:
                size = sizeof(FlowPtr);
                fdefs[i] = def_struct;
                gcdef = gcdef_struct;
                break;
            default:
                size = STACK_SLOT_SIZE;
                fdefs[i] = def_slot;
                gcdef = gcdef_slot;
            }

            fdefs[i].offset = offset;
            gcdef.offset = offset;
            if (unlikely(size > unsigned(INT32_MAX - offset))) {
                ReportError(InvalidArgument, "Struct layout exceeds the runtime offset range");
                return;
            }
            offset += size;

            if (has_gc)
                gcdefs.push_back(gcdef);
        }

        def.FieldDefs = fdefs;
        def.GCFieldCount = gcdefs.size();
        def.ByteSize = offset;

        if (!gcdefs.empty())
        {
            FlowStructFieldGCDef *pgcdefs = new FlowStructFieldGCDef[gcdefs.size()];
            memcpy(pgcdefs, gcdefs.data(), sizeof(FlowStructFieldGCDef)*gcdefs.size());
            def.FieldGCDefs = pgcdefs;
            AutoStructGCFields.push_back(pgcdefs);
        }
    }
#endif

    // Save some notable structures directly
    T_KnownStructTable::iterator it = KnownStructTable.find(sd.Name);
    if (it != KnownStructTable.end())
        *it->second.first = id;
}

// Global root handling

int ByteCodeRunner::RegisterRoot(StackSlot root)
{
    int n = nNativeRoots++;
    NativeRoots[n] = root;
    return n;
}

StackSlot ByteCodeRunner::LookupRoot(int i)
{
    T_NativeRoots::iterator it = NativeRoots.find(i);
    if (it != NativeRoots.end())
        return it->second;
    else
        return StackSlot::MakeVoid();
}

void ByteCodeRunner::ReleaseRoot(int i)
{
     NativeRoots.erase(i);
}

// Stack and memory functions

void ByteCodeRunner::StackError(RuntimeError error, bool overflow)
{
    const char *name = "unknown";
    switch (error) {
    case DatastackFull: name = "data"; break;
    case CallstackFull: name = "call"; break;
    case ClosurestackFull: name = "closure"; break;
    default:;
    }

    ReportError(error, "Stack %s in the %s stack.", (overflow ? "overflow" : "underflow"), name);
}

int ByteCodeRunner::PopStackInt() {
    StackSlot top = PopStackSlot();
    if (unlikely(!top.IsInt())) {
        ReportTagError(top, TInt, "PopStackInt()", NULL);
        return -1;
    }
    return top.GetInt();
}

FlowDouble ByteCodeRunner::PopStackDouble() {
    StackSlot top = PopStackSlot();
    if (unlikely(!top.IsDouble())) {
        ReportTagError(top, TDouble, "PopStackDouble()", NULL);
        return -1;
    }
    return top.GetDouble();
}

StackSlot ByteCodeRunner::AllocNativeObj(AbstractNativeValue *value)
{
    NativeValueBudget--;
    NativeValues[NextNativeIdx] = value;
    StackSlot name = StackSlot::MakeNative(NextNativeIdx++);
    value->registerSelf(name);
    return name;
}

AbstractNativeValue *ByteCodeRunner::GetNativeObj(NativeValueTypeBase *tag, const StackSlot &slot, bool fno)
{
    if (unlikely(!slot.IsNative())) {
        ReportTagError(slot, TNative, "GetNative()", NULL);
        return NULL;
    }

    T_NativeValues::iterator it = NativeValues.find(slot.GetNativeValId());

    if (unlikely(it == NativeValues.end() || it->second == NULL)) {
        ReportError(InvalidArgument, "Unknown native value index: %d", slot.GetNativeValId());
        return NULL;
    }

    AbstractNativeValue *value = it->second;

    for(NativeValueTypeBase *type = value->type(); type != tag; type = type->parent()) {
        if (unlikely(!type || !fno)) {
            ReportError(InvalidArgument, "Trying to use native value of type %s as type %s",
                        value->type()->name(), tag->name());
            return NULL;
        }
    }

    return value;
}

/*
 * Implements the DeleteNative native, which can be used to immediately free and invalidate native value.
 */
bool ByteCodeRunner::DeleteNative(const StackSlot &slot)
{
    if (unlikely(!slot.IsNative())) {
        ReportTagError(slot, TNative, "DeleteNative()", NULL);
        return false;
    }

    T_NativeValues::iterator it = NativeValues.find(slot.GetNativeValId());

    if (it != NativeValues.end())
    {
        FlowNativeObject *obj = it->second->nativeObject();

        if (obj != NULL)
        {
            // FlowNativeObject instances can refuse to be deleted
            if (!obj->flowDestroyObject())
                return false;

            obj->flowFinalizeObject();
        }

        delete it->second;
        NativeValues.erase(it);
        NativeValueBudget++;
    }

    return true;
}

StackSlot ByteCodeRunner::AllocNativeFn(NativeFunction *fn, FlowPtr cp)
{
    if (unsigned(fn->num_args()) > MAX_NATIVE_ARGS)
    {
        // Trying to call this native will overrun a stack buffer.
        // Increase the constant and recompile if this becomes a problem.
        ReportError(UnknownNativeName, "Too many args for native \"%s\": %d", fn->name(), fn->num_args());
        delete fn;
        return StackSlot::MakeVoid();
    }

    int id = Natives.size();
    Natives.push_back(fn);
    fn->debug_token_ = cp;

#ifdef FLOW_JIT
    if (JitProgram)
        JitProgram->RegisterNative(this, id, fn);
#endif

    return StackSlot::MakeNativeFn(id);
}

/*
 * Import native definitions from a flow-to-C++ compiled program.
 */
bool NativeProgram::InitFunctionTable(StackSlot *out, const FunctionSpec *in, unsigned count)
{
    for (unsigned i = 0; i < count; i++)
    {
        const FunctionSpec &spec = in[i];

        NativeFunction *native_fn = NULL;

        if (spec.native_name)
        {
            native_fn = owner->MakeNativeFunction(spec.native_name, spec.num_args, spec.code != NULL);

            if (unlikely(native_fn == NULL && spec.code == NULL)) {
                owner->ReportError(UnknownNativeName, "Unknown native: \"%s\"", spec.native_name);
                return false;
            }
        }

        if (native_fn == NULL)
            native_fn = new SimpleNative(spec.name, spec.num_args, spec.code);

        out[i] = owner->AllocNativeFn(native_fn, owner->LastInstructionPtr);
    }

    return true;
}

StackSlot ByteCodeRunner::AllocateNativeClosure(NativeClosurePtr ptr, const char *name, int num_args, void *data, int num_slots, ...)
{
    std::vector<StackSlot> buf(num_slots+1);
    StackSlot &base = buf[0];

    va_list vl;
    va_start(vl, num_slots);
    for (int i = 0; i < num_slots; ++i)
        buf[i+1] = va_arg(vl, StackSlot);
    va_end(vl);

    base = AllocNativeFn(new NativeClosure(name, num_args, ptr, data), NativeReturnInsn);
    if (unlikely(base.IsVoid())) return base;
    LocalRootDefinition frame(this, num_slots+1, buf.data()); (void)&frame;
    return AllocateClosure(base, num_slots, buf.data()+1); // ALLOC
}

StackSlot ByteCodeRunner::AllocateConstClosure(int num_args, StackSlot value) {
    if (unsigned(num_args) >= ConstClosureCache.size())
        ConstClosureCache.resize(num_args+1, StackSlot::MakeVoid());

    if (!ConstClosureCache[num_args].IsNativeFn())
        ConstClosureCache[num_args] = AllocNativeFn(new SimpleNative("$const$", num_args, const_closure), NativeReturnInsn);
    if (unlikely(ConstClosureCache[num_args].IsVoid())) return StackSlot::MakeVoid();

    LocalRootDefinition frame(this, 1, &value); (void)&frame;

    return AllocateClosure(ConstClosureCache[num_args], 1, &value); // ALLOC
}

/*
 * Perform allocation of a big object, or when the fast heap runs out.
 */
FlowPtr ByteCodeRunner::AllocateInner(unsigned size) {
    if (unsigned(size) > MAX_EPHEMERAL_ALLOC)
    {
        if (unsigned(size) > unsigned(hp_big_pos - hp_ref_end)) {
            ForceGC(size, true);
            if (IsErrorReported()) return HeapEnd;
        }

        FlowPtr nhp = FlowPtrAlignDown(hp_big_pos - size, 4);

        if (unlikely(nhp < hp_ref_end || nhp > hp_big_pos))
        {
            ReportError(HeapFull, "Cannot allocate big memory object: %d bytes.", size);
            return HeapEnd;
        }
        else {
            hp_big_pos = nhp;
    #ifdef FLOW_INSTRUCTION_PROFILING
            if (unlikely(ProfileMemStep))
            {
                ProfileMemBarrier += size;
                if (hp <= ProfileMemBarrier)
                    ProfileMemEvent(size, true);
            }
    #endif
            return hp_big_pos;
        }
    }

    // Collection empties the young generation. Only promotion needs old space here.
    ForceGC(0, gcStressTestEnabled && rand()%3==0);
    if (IsErrorReported()) return HeapEnd;

    FlowPtr nhp = FlowPtrAlignDown(hp - size, 4);
    if (unlikely(nhp < hpbound || nhp > hp)) {
        ReportError(HeapFull, "Cannot allocate memory: %d bytes.", size);
        return HeapEnd;
    }
    else {
        hp = nhp;
#ifdef FLOW_INSTRUCTION_PROFILING
        if (unlikely(hp <= ProfileMemBarrier))
            ProfileMemEvent(size);
#endif
        return hp;
    }
}

#ifdef FLOW_QT_BACKEND
StackSlot ByteCodeRunner::AllocateString(const QString &str) {
	return AllocateString(str.utf16(), str.length());
}
#endif

static unsigned stringAllocationSize(unsigned length)
{
    return length * FLOW_CHAR_SIZE + (length >> 16 ? sizeof(FlowStringRef) : 0);
}

// Allocate an uninitialized string and return its character buffer.
unicode_char *ByteCodeRunner::AllocateStringBuffer(StackSlot *out, unsigned length)
{
    assert(length > 0);

    const unsigned max_bytes = MAX_HEAP_SIZE / 2;
    if (unlikely(length > FLOW_MAX_STRING_LENGTH || max_bytes < 8 ||
                 length > (max_bytes - 8) / FLOW_CHAR_SIZE)) {
        ReportError(HeapFull, "String is too large for the heap.");
        return NULL;
    }

    unsigned bytes = length*FLOW_CHAR_SIZE;
    FlowPtr buf = Allocate(stringAllocationSize(length)); // ALLOC
    if (unlikely(IsErrorReported())) return NULL;

    if (length & 0xffff0000u)
    {
        FlowPtr str = buf;
        buf = str + sizeof(FlowStringRef);
        Memory.SetInt32(str, length & 0xffff);
        Memory.SetFlowPtr(str+4, buf);

        StackSlot::InternalSetString(*out, str, length>>16, true);
    }
    else
    {
        StackSlot::InternalSetString(*out, buf, length, false);
    }

    return (unicode_char*)Memory.GetRawPointer(buf, bytes, true);
}

/*
 * Allocate a reference to a string of the given length.
 *
 * Returns a pointer to the location where the address of the string buffer must be stored.
 */
FlowPtr *ByteCodeRunner::AllocateStringRef(StackSlot *out, unsigned length)
{
    static FlowPtr dummy = MakeFlowPtr(0);

    if (unlikely(length > FLOW_MAX_STRING_LENGTH)) {
        ReportError(HeapFull, "String reference is too large.");
        return NULL;
    }

    if (length == 0)
    {
        *out = StackSlot::MakeEmptyString();
        return &dummy;
    }

    if (length & 0xffff0000u)
    {
        FlowPtr str = Allocate(4 + 4);
        if (unlikely(IsErrorReported())) return NULL;

        Memory.SetInt32(str, length & 0xffff);
        StackSlot::InternalSetString(*out, str, length>>16, true);

        return (FlowPtr*)Memory.GetRawPointer(str+4, 4, true);
    }
    else
    {
        StackSlot::InternalSetString(*out, MakeFlowPtr(0), length, false);

        return &out->slot_private.PtrValue;
    }
}

StackSlot ByteCodeRunner::AllocateString(const unicode_char *str, size_t len) {
    if (len == 0)
        return StackSlot::MakeEmptyString();
    if (unlikely(len > FLOW_MAX_STRING_LENGTH)) {
        ReportError(HeapFull, "String is too large.");
        return StackSlot::MakeVoid();
    }

    StackSlot out;
    unicode_char *tmp = AllocateStringBuffer(&out, len); // ALLOC
    if (!tmp)
        return StackSlot::MakeVoid();

    if (str)
        memcpy(tmp, str, len * FLOW_CHAR_SIZE);

    return out;
}

#ifdef FLOW_MMAP_HEAP
// The large-string arena is page-aligned and already reserved. Named files
// may be shortened by an in-place writer in another runner. A read-only
// anonymous copy keeps even substrings of the old value independent of it.
static bool readPackedSnapshot(void *where, size_t size, FILE *file)
{
    return mmap(where, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON | MAP_FIXED, -1, 0) == where &&
           fread(where, 1, size, file) == size && mprotect(where, size, PROT_READ) == 0;
}

// A writable file can be updated through another name, even on a filesystem
// with coarse timestamps. Only reuse an immutable snapshot of the same bytes.
static bool matchesPackedFile(FILE *file, const unicode_char *snapshot, size_t bytes)
{
    const char *p = reinterpret_cast<const char *>(snapshot);
    char block[16384];
    while (bytes) {
        const size_t n = std::min(bytes, sizeof(block));
        if (fread(block, 1, n, file) != n || memcmp(block, p, n)) return false;
        p += n;
        bytes -= n;
    }
    return true;
}
#endif

StackSlot ByteCodeRunner::LoadFileAsString(std::string filename, bool temporary, bool legacy_file)
{
    StackSlot rv = StackSlot::MakeVoid();

    FILE *file = fopen(filename.c_str(), "rb");
    if (!file)
        return StackSlot::MakeVoid();

#ifdef FLOW_MMAP_HEAP
    // Both readers may have cached other spellings of an updated file.
    struct stat st;
    bool have_id = !temporary && fstat(fileno(file), &st) == 0 && S_ISREG(st.st_mode);
    auto &cache = legacy_file ? LegacyMappedFiles : MappedFiles;
    auto cached = cache.find(filename);
    if (!temporary && cached != cache.end()) {
        const auto &area = MappedAreas.at(GetStringAddr(cached->second));
        if (have_id && area->file_device == uint64_t(st.st_dev) &&
            area->file_inode == uint64_t(st.st_ino) && area->file_size == st.st_size &&
            matchesPackedFile(file, GetStringPtr(cached->second), size_t(st.st_size))) {
            fclose(file);
            return cached->second;
        }
        cache.erase(cached);
    }
#endif

    int64_t size = ReadFileLength(file);
    if (size == 0)
    {
        rv = StackSlot::MakeEmptyString();
    }
    else if (size > 0 && uint64_t(size) <= uint64_t(FLOW_MAX_STRING_LENGTH) * FLOW_CHAR_SIZE)
    {
        size_t length = size/FLOW_CHAR_SIZE+size%FLOW_CHAR_SIZE;
        size_t bytes = length * FLOW_CHAR_SIZE;

#ifdef FLOW_MMAP_HEAP
        if (bytes >= MIN_MMAP_SIZE && MapStringPtr >= MapAreaBase &&
            bytes <= FlowPtrToInt(MapStringPtr) - FlowPtrToInt(MapAreaBase))
        {
            FlowPtr map_ptr = FlowPtrAlignDown(MapStringPtr - bytes, Memory.PageSize());

            bool loaded = false;
            bool useArena = map_ptr >= MapAreaBase;
            // The arena lives until runner reset. Don't retain a private RAM
            // copy of every file ever read: spill into ordinary collectible
            // strings past the cache budget. Keep the arena option for a
            // value that would not fit in the managed heap, even after GC.
            size_t budget = std::min(size_t(FILE_MAP_MEMORY_SIZE), size_t(MAX_HEAP_SIZE / 4));
            size_t used = align_down(MAX_MEMORY_SIZE, Memory.PageSize()) - FlowPtrToInt(map_ptr);
            const unsigned request = stringAllocationSize(unsigned(length));
            if (useArena && !temporary && used > budget && request <= MAX_HEAP_SIZE / 2) {
                if (request <= MAX_EPHEMERAL_ALLOC) {
                    // Allocate handles young space (including promotion) itself.
                    useArena = request > EPHEMERAL_HEAP_SIZE;
                } else {
                    const size_t required = align_up(request, 4);
                    if (required > unsigned(hp_big_pos - hp_ref_end)) ForceGC(request, true);
                    if (IsErrorReported()) { fclose(file); return StackSlot::MakeVoid(); }
                    useArena = required > unsigned(hp_big_pos - hp_ref_end);
                }
            }
            if (useArena) {
                if (temporary) {
                    loaded = Memory.MapFile(map_ptr, size, file);
                } else {
                    loaded = readPackedSnapshot(Memory.GetRawPointer(map_ptr, bytes, true), size_t(size), file);
                    if (!loaded) {
                        Memory.DecommitRange(map_ptr, MapStringPtr);
                        if (fseek(file, 0, SEEK_SET) != 0) {
                            fclose(file);
                            return StackSlot::MakeVoid();
                        }
                    }
                }
            }
            if (loaded)
            {
                if (FlowPtr *ref = AllocateStringRef(&rv, length)) {
                    *ref = map_ptr;
                    MappedAreaInfo::Ptr area(new MappedAreaInfo(map_ptr, bytes));
                    if (have_id) {
                        area->file_device = st.st_dev;
                        area->file_inode = st.st_ino;
                        area->file_size = size;
                    }
                    MappedAreas[map_ptr] = area;
                    MapStringPtr = map_ptr;

                    if (have_id) {
                        cache[filename] = rv;
                        area->filename = filename;
                    }
                } else {
                    Memory.DecommitRange(map_ptr, MapStringPtr);
                }
            }
        }
#endif

        if (rv.IsVoid() && !IsErrorReported())
        {
            StackSlot out;
            unicode_char *p = AllocateStringBuffer(&out, length);

            if (p) {
                // mmap zero-fills the partial page at EOF; match its trailing code unit.
                p[length - 1] = 0;
                if (fread(p, 1, size_t(size), file) == size_t(size))
                    rv = out;
            }
        }
    }

    if (legacy_file && size > 0 && rv.IsString())
        LegacyFileBytes[GetStringAddr(rv)] = size_t(size);
    fclose(file);
    if (temporary)
        remove(filename.c_str());
    return rv;
}

void ByteCodeRunner::InvalidateFileCache(std::string filename)
{
#ifdef FLOW_MMAP_HEAP
    MappedFiles.erase(filename);
    LegacyMappedFiles.erase(filename);
#endif
}

StackSlot ByteCodeRunner::AllocateUninitializedArray(uint64_t len)
{
    assert(len > 0);

    if (unlikely(!FlowSlotsFit(len, 4, std::min(MAX_HEAP_SIZE / 2, unsigned(INT_MAX))))) {
        ReportError(HeapFull, "Array is too large for the heap.");
        return StackSlot::MakeEmptyArray();
    }
    unsigned bytes = len * STACK_SLOT_SIZE;

    FlowPtr buf = Allocate(bytes + 4); // ALLOC

    if (unlikely(IsErrorReported()))
        return StackSlot::MakeEmptyArray();

    Memory.SetInt32(buf, len & 0xffffu);

    if (len & 0xffff0000u) {
        return StackSlot::InternalMakeArray(buf, len>>16, true);
    } else {
        return StackSlot::InternalMakeArray(buf, len, false);
    }
}

StackSlot ByteCodeRunner::AllocateRef(const StackSlot &value) {
    unsigned id = NextRefId++;

    FlowPtr buf = Allocate(STACK_SLOT_SIZE + 4); // ALLOC
    if (unlikely(IsErrorReported())) return StackSlot::MakeVoid();
    Memory.SetInt32(buf, id & 0xffffu);

    SetMemorySlot(buf+4, 0, value);

    StackSlot rv;
    if (id & 0xffff0000u) {
        rv = StackSlot::InternalMakeRefTo(buf, id>>16, true);
    } else {
        rv = StackSlot::InternalMakeRefTo(buf, id, false);
    }

    return rv;
}

StackSlot ByteCodeRunner::AllocateArray(int64_t length, StackSlot *data) { // data must be immovable
    if (length <= 0)
        return StackSlot::MakeEmptyArray();

    StackSlot rv = AllocateUninitializedArray(length);
    if (unlikely(IsErrorReported()))
        return rv;
    StackSlot *buf = GetArrayWritePtr(rv, length);

    if (data)
        memcpy(buf, data, length * STACK_SLOT_SIZE);
    else
        memset(buf, -1, length * STACK_SLOT_SIZE);

    return rv;
}

StackSlot ByteCodeRunner::AllocateStringArray(const std::vector<std::string> &utf8)
{
    StackSlot list = AllocateArray(utf8.size());
    if (unlikely(IsErrorReported())) return StackSlot::MakeVoid();
    LocalRootDefinition frame(this, 1, &list);
    for (size_t i = 0; i < utf8.size(); ++i) {
        StackSlot item = AllocateString(parseUtf8(utf8[i]));
        if (unlikely(IsErrorReported())) return StackSlot::MakeVoid();
        SetArraySlot(list, i, item);
    }
    return list;
}

StackSlot ByteCodeRunner::AllocateUninitializedClosure(unsigned short len, FlowPtr code)
{
    int bytes = len * STACK_SLOT_SIZE;
    FlowPtr buf = Allocate(bytes + 4 + 4) + 4; // ALLOC

    if (unlikely(IsErrorReported())) return StackSlot::MakeVoid();
    Memory.SetFlowPtr(buf-4, code);
    Memory.SetInt32(buf, len);

    return StackSlot::InternalMakeClosurePointer(buf, len);
}

FlowPtr ByteCodeRunner::AllocateClosureBuffer(int code, unsigned short len, StackSlot *data) {
    int bytes = len * STACK_SLOT_SIZE;
    FlowPtr buf = Allocate(bytes + 4 + 4) + 4; // ALLOC
    if (unlikely(IsErrorReported()))
        return MakeFlowPtr(0);

    Memory.SetInt32(buf-4, code);
    Memory.SetInt32(buf, len);

    if (data)
        CopySlots(buf+4, data, len);
    else
        Memory.FillBytes(buf+4, -1, bytes);

    return buf;
}

StackSlot ByteCodeRunner::AllocateRawStruct(StructDef &def, bool clear)
{
#ifdef FLOW_COMPACT_STRUCTS
    if (def.FieldsCount == 0)
        return StackSlot::MakeStruct(def.EmptyPtr, def.StructId);

    assert(def.ByteSize >= 8);
    FlowPtr buf = Allocate(def.ByteSize);

    FlowStructHeader *ph = Memory.GetStructPointer(buf, true);
    ph->StructId = def.StructId;
    ph->GC_Tag = unlikely(buf >= hp_ref_base) ? NextGCTag : 0;

    if (clear)
        memset(ph->Bytes+4, 0, def.ByteSize-4);
#else
    if (def.FieldsCount == 0)
        return StackSlot::Make(TStruct, MakeFlowPtr(0), def.StructId);

    int bytes = def.FieldsCount * STACK_SLOT_SIZE;
    FlowPtr buf = Allocate(bytes);
    if (clear)
        Memory.FillBytes(buf, 0, bytes);
#endif

    return StackSlot::MakeStruct(buf, def.StructId);
}

#ifdef FLOW_COMPACT_STRUCTS
void ByteCodeRunner::StructSlotPack(const StackSlot &str, const StackSlot *src, int start, unsigned count)
{
    StructDef &def = StructDefs[str.GetStructId()];
    FlowStructHeader *ph = Memory.GetStructPointer(str.GetRawStructPtr(), true);

    for (unsigned int i = 0; i < count; i++)
    {
        const FlowStructFieldDef &fd = def.FieldDefs[start + i];

        if (unlikely(!fd.fn_set(ph->Bytes + fd.offset, src[i])))
        {
            ReportTagError(src[i], fd.tag, def.FieldNames[start+i].c_str(), "StructSlotPack");
            return;
        }
    }

    if (unlikely(ph->GC_Tag))
        RegisterWrite(ph, str.GetRawStructPtr());
}

void ByteCodeRunner::StructSlotUnpack(const StackSlot &str, StackSlot *tgt, int start, unsigned count)
{
    StructDef &def = StructDefs[str.GetStructId()];
    FlowStructHeader *ph = Memory.GetStructPointer(str.GetRawStructPtr(), false);

    for (unsigned int i = 0; i < count; i++)
    {
        const FlowStructFieldDef &fd = def.FieldDefs[start + i];
        tgt[i] = fd.fn_get(ph->Bytes + fd.offset, this);
    }
}
#endif

StackSlot ByteCodeRunner::AllocateStruct(const char *name, unsigned size)
{
    T_StructNameIds::iterator it = StructNameIds.find(std::string(name));

    if (unlikely(it == StructNameIds.end())) {
        ReportError(InvalidArgument, "Unknown structure name: '%s'", name);
        return StackSlot::MakeVoid();
    }

    int id = it->second;

    StructDef *def = &StructDefs.at(id);
    if (unlikely(unsigned(def->FieldsCount) != size)) {
        ReportError(InvalidArgument, "Structure '%s' actually has size %d, not %d", name, def->FieldsCount, size);
        return StackSlot::MakeVoid();
    }

    return AllocateRawStruct(*def);
}

StackSlot ByteCodeRunner::AllocateKnownStruct(const char *name, unsigned size, int id, StackSlot *data)
{
    if (unlikely(id < 0))
    {
        ReportError(InvalidArgument, "Undefined structure: '%s'", name);
        return StackSlot::MakeVoid();
    }

    StackSlot rv = AllocateRawStruct(StructDefs[id], data==NULL);
    if (data)
        StructSlotPack(rv, data, 0, size);
    return rv;
}

unicode_string ByteCodeRunner::GetString(const StackSlot &str)
{
    if (unlikely(!str.IsString())) {
        ReportTagError(str, TString, "GetString()", NULL);
        return unicode_string();
    }

    unsigned len;
    const void *data = GetStringPtrSize(str, &len);
    return unicode_string((unicode_char*)data, len);
}

#ifdef FLOW_QT_BACKEND
QString ByteCodeRunner::GetQString(const StackSlot &str)
{
    if (unlikely(!str.IsString())) {
        ReportTagError(str, TString, "GetQString()", NULL);
        return NULL;
    }

    unsigned len;
    const void *data = GetStringPtrSize(str, &len);
    return QString::fromUtf16((unicode_char*)data, len);
}
#endif

FlowPtr ByteCodeRunner::MoveStackToHeap(int num_slots, bool with_size)
{
    if (num_slots == 0)
        return MakeFlowPtr(0);

    if (unlikely(DataStack.size() < unsigned(num_slots))) {
        StackError(DatastackFull, false);
        return MakeFlowPtr(0);
    }

    const unsigned header = with_size ? 4 : 0;
    if (unlikely(!FlowSlotsFit(num_slots, header))) {
        ReportError(HeapFull, "Stack slot buffer is too large.");
        return MakeFlowPtr(0);
    }
    int bytes = num_slots * STACK_SLOT_SIZE;
    FlowPtr base = Allocate(bytes + header); // ALLOC
    if (unlikely(IsErrorReported()))
        return MakeFlowPtr(0);

    if (with_size)
        Memory.SetInt32(base, num_slots);
    FlowPtr ptr = base + header;

    Memory.SetBytes(ptr, DataStack.pop_ptr(num_slots), bytes);
    if (ptr >= hp_big_pos)
        SlotWriteSet.addInterval(ptr, ptr + bytes);
    return ptr;
}

void ByteCodeRunner::MoveStructToStack(StackSlot str, unsigned count)
{
    if (unlikely(MAX_DATA_STACK - DataStack.size() < unsigned(count))) {
        ReportError(DatastackFull, "Cannot push %d items to the data stack.", count);
        return;
    }

    StructSlotUnpack(str, DataStack.push_ptr(count), 0, count);
}

// Disassembly

bool ByteCodeRunner::IsInstructionStart(FlowPtr address) const
{
    return address <= NativeReturnInsn && InstructionStarts[FlowPtrToInt(address)];
}

bool ByteCodeRunner::IsCallableAddress(FlowPtr address) const
{
    return address < NativeReturnInsn && InstructionStarts[FlowPtrToInt(address)];
}

// File and buffer Init can leave an mmap untouched. Prepare before the first
// interpreted entry or trap installation, never on JIT/native constant data.
bool ByteCodeRunner::PrepareInterpreter()
{
    if (!has_interpreter_code || Code.GetSize() == 0) return false;
    // A built index stays valid after a runtime error; the debugger still needs it then.
    if (!InstructionStarts.empty()) return true;
    if (IsErrorReported()) return false;
    try {
        const int size = Code.GetSize() - 1;
        CodeMemory reader(Memory.GetRawPointer(CodeStartPtr(), size, true), 0, size);
        reader.BuildInstructionIndex(InstructionStarts);
        return true;
    } catch (const CodeMemory::DecodeError &error) {
        ReportError(InvalidOpCode, "%s", error.what());
        return false;
    }
}

bool ByteCodeRunner::Disassemble(std::map<FlowPtr,FlowInstruction> *pmap, FlowPtr start_position, unsigned size)
{
    FlowPtr old_pos = Code.GetPosition();
    Code.SetPosition(start_position);

    std::map<FlowPtr,FlowInstruction>::iterator it = pmap->begin();
#ifdef DEBUG_FLOW
    while (Code.GetPosition() - start_position < int(size) && !Code.Eof())
#else
    while (int(Code.GetPosition()) - int(start_position) < int(size) && !Code.Eof())
#endif
    {
        FlowPtr pos = Code.GetPosition();

        it = pmap->insert(it, std::make_pair(pos, FlowInstruction()));

        FlowInstruction &insn = it->second;

        bool ok = Code.ParseOpcode(&insn);

        if (!ok)
        {
            switch (insn.op)
            {
            case CBreakpoint:
                {
        #ifdef FLOW_DEBUGGER
                    std::map<FlowPtr,OpCode>::iterator it = BreakpointOpcodeBackup.find(pos);
                    if (it != BreakpointOpcodeBackup.end())
                    {
                        insn.op = it->second;
                        // A breakpoint can sit on top of a pending coverage trap.
#ifdef FLOW_INSTRUCTION_PROFILING
                        if (insn.op == CCodeCoverageTrap && FlowPtrToInt(pos) < CoverageCodeBackup.size())
                            insn.op = OpCode(CoverageCodeBackup[FlowPtrToInt(pos)]);
#endif
                        ok = Code.ParseOpcode(&insn, true);
                    }
        #endif
                    break;
                }

            case CCodeCoverageTrap:
                {
        #ifdef FLOW_INSTRUCTION_PROFILING
                    size_t offset = pos - CodeStartPtr();
                    if (ProfileCodeCoverage && offset < CoverageCodeBackup.size())
                    {
                        insn.op = (OpCode)CoverageCodeBackup[offset];
                        ok = Code.ParseOpcode(&insn, true);
                    }
        #endif
                    break;
                }

            default:
                break;
            }

            if (!ok)
            {
                pmap->erase(it);

                Code.SetPosition(old_pos);
                return false;
            }
        }
    }

    Code.SetPosition(old_pos);
    return true;
}

void ByteCodeRunner::Disassemble(ostream &flow_out, FlowPtr start_position, unsigned size)
{
    FlowInstruction::Map table;

    Disassemble(&table, start_position, size);

    for (FlowInstruction::Map::iterator it = table.begin(); it != table.end(); ++it)
        flow_out << stl_sprintf("   0x%08x:\t",FlowPtrToInt(it->first)) << it->second << endl;
}

void ByteCodeRunner::enableGCStressTest()
{
    gcStressTestEnabled = true;
}

// Error reporting
void ByteCodeRunner::DoReportError(RuntimeError code) {
    if (IsErrorReported()) return;
    // HeapFull must block GC before the debugger can stop on the error.
    // Other errors keep their existing debugger and Flow crash-handler order.
    if (code == HeapFull) LastError = code;

    stringstream info_str;
    info_str << "Error during last opcode [0x" << hex << FlowPtrToInt(LastInstructionPtr)
             << "]: " << dec << code << endl;

#ifdef FLOW_JIT
    if (!JitProgram)
#endif
        info_str << "Location: " << AddressToFunction(LastInstructionPtr) << endl;

    info_str << "DataStack.size() = " << DataStack.size()
             << ", CallStack.size() = " << CallStack.size()
             << "hp = " << hex << FlowPtrToInt(hp)
             << ", HeapStart = 0x" << FlowPtrToInt(HeapStart)
             << ", HeapEnd = 0x" << FlowPtrToInt(HeapEnd)
             << dec << endl;

#ifdef FLOW_JIT
    if (!JitProgram)
#endif
        Disassemble(info_str, LastInstructionPtr, 1);

#ifdef FLOW_DEBUGGER
    if (!DebuggerPtr)
#endif
    PrintCallStack(info_str, true);

    LastErrorInfo = info_str.str();
    flow_err << LastErrorDescr << endl << LastErrorInfo << endl;

#ifdef FLOW_DEBUGGER
    if (DebuggerPtr)
        DebuggerPtr->onError(code, LastInstructionPtr);
#endif

    if (code == DivideByZerro || code == InvalidArgument || code == InvalidFieldName)
        callFlowCrashHandlers(LastErrorDescr + "\n" + LastErrorInfo);

    LastError = code;

    NotifyHostEvent(NativeMethodHost::HostEventError);
}

void ByteCodeRunner::PrintDataStack() {
    flow_err << "Stack:\n";
	int n = DataStack.size()-10;
	for (int i = DataStack.size()-1; i >= n && i >= 0; i--) {
        PrintData(flow_err, DataStack[i]);
        flow_err << endl;
    }
}

void ByteCodeRunner::ReportError(RuntimeError code, const char *msg, ...) {
    if (IsErrorReported()) return;
    va_list vl;
    va_start(vl, msg);
    LastErrorDescr = stl_vsprintf(msg, vl);
    va_end(vl);
    DoReportError(code);
}

const char * tag2string(int tag) {
	switch (tag) {
	case TVoid: return "void";
	case TBool: return "bool";
	case TInt: return "int";
	case TDouble: return "double";
	case TString: return "string";
	case TArray: return "array";
	case TStruct: return "struct";
	case TCodePointer: return "codepointer";
	case TNativeFn: return "nativefn";
	case TRefTo: return "ref";
	case TNative: return "native";
	case TClosurePointer: return "closure";
    case TCapturedFrame: return "native/frame";
	}
	return "Unknown Tag";
}

void ByteCodeRunner::ReportTagError(const StackSlot &slot, DataTag expected, const char *varname, const char *msg, ...) {
    if (IsErrorReported()) return;
    LastErrorDescr = stl_sprintf("Invalid Tag: %s (%s expected, %s found)", varname, tag2string(expected), tag2string(slot.GetType()));
    if (msg != NULL) {
        va_list vl;
        va_start(vl, msg);
        LastErrorDescr += "\n" + stl_vsprintf(msg, vl);
        va_end(vl);
    }
    DoReportError(InvalidArgument);
}

void ByteCodeRunner::ReportStructError(const StackSlot &slot, int expected_id, const char *varname, const char *msg, ...) {
    if (IsErrorReported()) return;
    if (!slot.IsStruct())
        LastErrorDescr = stl_sprintf("Invalid Tag: %s (struct expected, %s found)", varname, tag2string(slot.GetType()));
    else
    {
        StructDef *edef = safeVectorPtrAt(StructDefs, expected_id);
        StructDef *rdef = safeVectorPtrAt(StructDefs, slot.GetStructId());

        LastErrorDescr = stl_sprintf(
            "Invalid struct: %s (%s expected, %s (%d) found)",
            varname,
            edef?edef->Name.c_str():"?",
            rdef?rdef->Name.c_str():"?",
            slot.GetStructId()
        );
    }
    if (msg != NULL) {
        va_list vl;
        va_start(vl, msg);
        LastErrorDescr += "\n" + stl_vsprintf(msg, vl);
        va_end(vl);
    }
    DoReportError(InvalidArgument);
}

// Instruction interpreter

// Define on-stack arg references; only valid if the
// memory buffer is guaranteed not to be reallocated.
#define RUNNER_RefArgs1(arg0) \
    const StackSlot &arg0 = GetStackSlotRef(0);
#define RUNNER_RefArgs2(arg1, arg0) \
    const StackSlot &arg1 = GetStackSlotRef(1); \
    const StackSlot &arg0 = GetStackSlotRef(0);

// Like above, but the first argument is made writable
#define RUNNER_RefArgsRet1(rv_arg0) \
    StackSlot &rv_arg0 = *GetStackSlotPtr(0);
#define RUNNER_RefArgsRet2(rv_arg1, arg0) \
    StackSlot &rv_arg1 = *GetStackSlotPtr(1); \
    const StackSlot &arg0 = GetStackSlotRef(0);

#define RUNNER_CheckTag(tag, slot) \
    if (unlikely(!slot.Is##tag())) { \
        ReportTagError(slot, tag, #slot, NULL); \
        return; \
    }

#define RUNNER_CheckTag2(tag, slot1, slot2) \
    RUNNER_CheckTag(tag, slot1) \
    RUNNER_CheckTag(tag, slot2)


inline void ByteCodeRunner::DoReturn(bool closure)
{
    if (unlikely(!HasOperands(1))) {
        ReportError(StackCorruption, "Missing return value in the current frame");
        return;
    }

    CallFrame *frame = CallStackPop();
    if (unlikely(!frame))
        return;
    if (unlikely(!IsInstructionStart(frame->last_pc))) {
        ReportError(InvalidCall, "Invalid return instruction address");
        return;
    }

#ifdef FLOW_DEBUGGER
    if (unlikely(frame->is_closure != closure))
    {
        ReportError(StackCorruption, "Wrong return type for the frame: %d", closure);
        return;
    }
#endif

    // Copy the result to the right place
    DataStack[FramePointer] = DataStack.top();
    DataStack.resize(FramePointer+1);

    Code.SetPosition(LastInstructionPtr = frame->last_pc);
    FramePointer = frame->last_frame;
    LocalEnd = frame->last_local_end;
    closurepointer = frame->last_closure;

#ifdef FLOW_DEBUGGER
    ImpersonateInsn = frame->impersonate_pc;

    if (unlikely(DbgReturnTrap))
    {
        if (DebuggerPtr)
            DebuggerPtr->onReturnTrap(Code.GetPosition());
    }
#endif
}

void ByteCodeRunner::DoPlus(StackSlot &val1, const StackSlot &val2)
{
    if (val1.IsInt() && val2.IsInt())
        val1.SetIntValue(val1.GetInt() + val2.GetInt());
    else if (val1.IsDouble() && val2.IsDouble())
        val1.SetDoubleValue(val1.GetDouble() + val2.GetDouble());
    else if (val1.IsString() && val2.IsString())
        DoPlusString(val1, val2);
    else
        ReportError(InvalidArgument, "Error in arguments types in CPlus: %s + %s",
                    tag2string(val1.GetType()), tag2string(val2.GetType()));
}

void ByteCodeRunner::DoPlusString(ByteCodeRunner *self, StackSlot &val1, const StackSlot &val2)
{
    if (val2.IsEmpty())
        return;

    if (val1.IsEmpty())
    {
        val1 = val2;
        return;
    }

    self->ConcatNonEmptyStrings(val1, val2, NULL);
}

void ByteCodeRunner::DoPlusString3(ByteCodeRunner *self, StackSlot &first, const StackSlot &second, const StackSlot &third)
{
    if (third.IsEmpty()) return DoPlusString(self, first, second);
    if (second.IsEmpty()) return DoPlusString(self, first, third);
    if (first.IsEmpty()) {
        first = second;
        return DoPlusString(self, first, third);
    }
    self->ConcatNonEmptyStrings(first, second, &third);
}

void ByteCodeRunner::ConcatNonEmptyStrings(StackSlot &first, const StackSlot &second, const StackSlot *third)
{
    const unsigned l1 = GetStringSize(first), l2 = GetStringSize(second);
    const unsigned l3 = third ? GetStringSize(*third) : 0;
    const uint64_t length = uint64_t(l1) + l2 + l3;
    if (unlikely(length > FLOW_MAX_STRING_LENGTH)) {
        ReportError(HeapFull, "Concatenated string is too large.");
        return;
    }
    const unsigned bytes1 = l1 * FLOW_CHAR_SIZE, bytes2 = l2 * FLOW_CHAR_SIZE;
    const uint64_t addr2 = FlowPtrToInt(GetStringAddr(second));
    StackSlot result;

    if (uint64_t(FlowPtrToInt(GetStringAddr(first))) + bytes1 == addr2 &&
        (!third || addr2 + bytes2 == FlowPtrToInt(GetStringAddr(*third))))
    {
        // Adjacent slices already form the complete string.
        FlowPtr *rp = AllocateStringRef(&result, unsigned(length)); // ALLOC
        if (!rp) return;
        *rp = GetStringAddr(first);
    }
    else
    {
        unicode_char *dest = AllocateStringBuffer(&result, unsigned(length)); // ALLOC
        if (!dest) return;

        // Allocation can move the operands. Read their addresses from the rooted slots again.
        Memory.GetBytes(GetStringAddr(first), dest, bytes1);
        Memory.GetBytes(GetStringAddr(second), dest + l1, bytes2);
        if (third) Memory.GetBytes(GetStringAddr(*third), dest + l1 + l2, l3 * FLOW_CHAR_SIZE);
    }
    first = result;
}

void ByteCodeRunner::DoMinus(StackSlot &val1, const StackSlot &val2) {
    if (val1.IsInt() && val2.IsInt())
        val1.SetIntValue(val1.GetInt() - val2.GetInt());
    else if (val1.IsDouble() && val2.IsDouble())
        val1.SetDoubleValue(val1.GetDouble() - val2.GetDouble());
    else
        ReportError(InvalidArgument, "Error in arguments types in CMinus: %s - %s",
                    tag2string(val1.GetType()), tag2string(val2.GetType()));
}

void ByteCodeRunner::DoMultiply(StackSlot &val1, const StackSlot &val2) {
    if (val1.IsInt() && val2.IsInt())
        val1.SetIntValue(val1.GetInt() * val2.GetInt());
    else if (val1.IsDouble() && val2.IsDouble())
        val1.SetDoubleValue(val1.GetDouble() * val2.GetDouble());
    else
        ReportError(InvalidArgument, "Error in arguments types in CMultiply: %s + %s",
                    tag2string(val1.GetType()), tag2string(val2.GetType()));
}

void ByteCodeRunner::DoDivide(StackSlot &val1, const StackSlot &val2) {
    // TODO: division by zero
    if (val1.IsInt() && val2.IsInt())
        val1.SetIntValue(val1.GetInt() / val2.GetInt());
    else if (val1.IsDouble() && val2.IsDouble())
        val1.SetDoubleValue(val1.GetDouble() / val2.GetDouble());
    else
        ReportError(InvalidArgument, "Error in arguments types in CDivide: %s + %s",
                    tag2string(val1.GetType()), tag2string(val2.GetType()));
}

void ByteCodeRunner::DoModulo(StackSlot &val1, const StackSlot &val2) {
    // TODO: division by zero
    if (val1.IsInt() && val2.IsInt())
        val1.SetIntValue(val1.GetInt() % val2.GetInt());
    else if (val1.IsDouble() && val2.IsDouble())
        val1.SetDoubleValue(fmod(val1.GetDouble(), val2.GetDouble()));
    else
        ReportError(InvalidArgument, "Error in arguments types in CModulo");
}

inline void ByteCodeRunner::DoNegate(StackSlot &val) {
    if (val.IsInt())
        val.SetIntValue(-val.GetInt());
    else if (val.IsDouble())
        val.SetDoubleValue(-val.GetDouble());
    else
        ReportError(InvalidArgument, "Error in arguments types in CNegative");
}

inline void ByteCodeRunner::DoEqual() {
    RUNNER_RefArgsRet2(val1, val2);
    int c = Compare(val1, val2);
    StackSlot::SetBool(val1, (c == 0) ? 1 : 0);
    DiscardStackSlots(1);
}

inline void ByteCodeRunner::DoLessThan() {
    RUNNER_RefArgsRet2(val1, val2);
    int c = Compare(val1, val2);
    StackSlot::SetBool(val1, (c < 0) ? 1 : 0);
    DiscardStackSlots(1);
}

inline void ByteCodeRunner::DoLessEqual() {
    RUNNER_RefArgsRet2(val1, val2);
    int c = Compare(val1, val2);
    StackSlot::SetBool(val1, (c <= 0) ? 1 : 0);
    DiscardStackSlots(1);
}

inline void ByteCodeRunner::DoNot() {
    RUNNER_RefArgsRet1(flag);
    RUNNER_CheckTag(TBool, flag);
    flag.SetBoolValue(!flag.GetBool());
}

inline void ByteCodeRunner::DoArrayGet() {
    RUNNER_RefArgsRet2(array, index);
    RUNNER_CheckTag(TArray, array);
    RUNNER_CheckTag(TInt, index);
    int len = GetArraySize(array);
    if (unlikely(index.GetInt() < 0 || index.GetInt() >= len)) {
        PrintDataStack();
        ReportError(InvalidArgument, "Array index out of bounds: %d", index.GetInt());
    }
    array = GetArraySlot(array, index.GetInt());
    DiscardStackSlots(1);
}

inline void ByteCodeRunner::DoRefTo() {
    RUNNER_RefArgsRet1(ref);
    ref = AllocateRef(ref); // ALLOC
}

inline void ByteCodeRunner::DoDeref() {
    RUNNER_RefArgsRet1(ref);
    RUNNER_CheckTag(TRefTo, ref);
    ref = Memory.GetStackSlot(ref.GetRawRefPtr());
}

/*
 * Register updates to old generation objects for fast GC.
 */
void ByteCodeRunner::RegisterWrite(FlowPtr slot, unsigned count) {
    if (slot >= hp_big_pos)
        SlotWriteSet.addInterval(slot, slot + count*STACK_SLOT_SIZE);
}

void ByteCodeRunner::RegisterWrite(FlowPtr slot) {
    if (slot >= hp_ref_base && slot < hp_ref_end)
        RefWriteMask[(slot-hp_ref_base)/(sizeof(FlowHeapRef)*REF_MASK_STEP)] = true;
    else if (slot >= hp_big_pos)
        SlotWriteSet.addInterval(slot, slot+STACK_SLOT_SIZE);
}

#ifdef FLOW_COMPACT_STRUCTS
void ByteCodeRunner::RegisterWrite(FlowStructHeader *ptr, FlowPtr base) {
    if (ptr->GC_Tag != 0)
    {
        ptr->GC_Tag = 0;
        if (base >= hp_ref_base && StructDefs[ptr->StructId].GCFieldCount > 0)
            StructWriteSet.push_back(base);
    }
}
#endif

inline void ByteCodeRunner::DoSetRef() {
    RUNNER_RefArgsRet2(ref, value);
    RUNNER_CheckTag(TRefTo, ref);
    RegisterWrite(ref.GetRawRefPtr());
    Memory.SetStackSlot(ref.GetRawRefPtr(), value);
    DiscardStackSlots(1);
    StackSlot::SetVoid(ref);
}

inline void ByteCodeRunner::DoInt2Double() {
    RUNNER_RefArgsRet1(value);
    RUNNER_CheckTag(TInt, value);
    StackSlot::SetDouble(value, FlowDouble(value.GetInt()));
}

StackSlot ByteCodeRunner::DoInt2String(ByteCodeRunner *self, const StackSlot &value) {
    if (unlikely(!value.IsInt())) {
        self->ReportTagError(value, TInt, "value", NULL);
        return StackSlot::MakeVoid();
    }

    char buf[40] = {0};
    snprintf(buf, sizeof(buf), "%d", value.GetInt());
    return self->AllocateString(buf); // ALLOC
}

inline void ByteCodeRunner::DoDouble2Int() {
    RUNNER_RefArgsRet1(value);
    RUNNER_CheckTag(TDouble, value);
    StackSlot::SetInt(value, int(value.GetDouble()));
}

static std::string double2string(double val, bool force_pt) {
    stringstream ss;
    ss.precision(15);
    ss << val;

    std::string rv = ss.str();
    if (force_pt && rv.find('.') == std::string::npos && rv.find('e') == std::string::npos)
        rv += ".0";
    return rv;
}

StackSlot ByteCodeRunner::DoDouble2String(ByteCodeRunner *self, const StackSlot &value) {
    double aval;

    if (likely(value.IsDouble())) {
        aval = value.GetDouble();
    } else if (value.IsInt()) {
        // Hack: be more robust
        aval = value.GetInt();
    } else {
        aval = 0.0;
        self->ReportTagError(value, TDouble, "value", NULL);
    }

    return self->AllocateString(parseUtf8(double2string(aval, false))); // ALLOC
}

inline void ByteCodeRunner::DoField(int i) {
    RUNNER_RefArgsRet1(struct_ref);
    RUNNER_CheckTag(TStruct, struct_ref);

    int size = GetStructSize(struct_ref);
    if (likely(i >= 0 && i < size))
        struct_ref = GetStructSlot(struct_ref, i);
    else
        ReportError(InvalidArgument, "Field index out of bounds: %d (size %d)", i, size);
}

inline void ByteCodeRunner::DoSetMutable(int i) {
    RUNNER_RefArgsRet2(struct_ref, val_ref);
    RUNNER_CheckTag(TStruct, struct_ref);

    int size = GetStructSize(struct_ref);
    if (likely(i >= 0 && i < size))
    {
        StructDef &def = StructDefs[struct_ref.GetStructId()];

        if (likely(def.IsMutable[i]))
            SetStructSlot(struct_ref, i, val_ref);
        else
            ReportError(InvalidArgument, "Field %d is not mutable in %s", i, def.Name.c_str());
    }
    else
        ReportError(InvalidArgument, "Field index out of bounds: %d (size %d)", i, size);

    DiscardStackSlots(1);
    StackSlot::SetVoid(struct_ref);
}

/*
 * Optimization of struct field access by field name by generating lookup tables
 * for each used name. The lookup table index is stored in unnecessary bytes
 * within the instruction.
 */

int StructDef::findField(const char *name, int length)
{
    for (int i = 0; i < FieldsCount && size_t(i) < FieldNames.size(); ++i)
    {
        if (FieldNames[i].compare(0, std::string::npos, name, length) == 0)
            return i;
    }

    return -1;
}

int ByteCodeRunner::LookupFieldName(const StackSlot &struct_ref, char const * n, int length, void *idx, StructDef **pdef)
{
    StructDef *def = safeVectorPtrAt(StructDefs, struct_ref.GetStructId());

    if (unlikely(def == NULL || def->Name.empty())) {
        ReportError(UnknownStructDefId, "Unknown struct kind: %d", struct_ref.GetStructId());
        return -1;
    }

    *pdef = def;

    int field_id = -1;

    if (idx)
    {
        int16_t cached_id;
        memcpy(&cached_id, idx, sizeof(cached_id));
        int id = cached_id;

        // Initially the bytes are zero, so look up or allocate an id for this field name
        if (id == 0)
        {
            std::string name(n, length);
            id = name == "structname" ? -1 : safeMapAt(FieldRefIds, name, 0);

            if (id == 0 && FieldRefIds.size() < INT16_MAX) {
                id = int(FieldRefIds.size()) + 1;
                FieldRefIds[name] = id;
            }

            cached_id = int16_t(id);
            memcpy(idx, &cached_id, sizeof(cached_id));
        }

        if (id == -1)
            return -2;
        if (unlikely(size_t(id) > FieldRefIds.size())) {
            ReportError(InvalidFieldName, "Invalid field name cache ID");
            return -1;
        }

        if (id == 0) // Cache capacity reached; use the uncached lookup.
            field_id = def->findField(n, length);
        else if (def->FieldsCount == 0)
            field_id = -1;
        else
        {
            // Initialize lookup table for this struct definition if necessary
            if (def->FieldIds.size() < unsigned(id))
            {
                def->FieldIds.resize(FieldRefIds.size(), -1);

                for (int i = 0; i < def->FieldsCount && size_t(i) < def->FieldNames.size(); i++)
                {
                    int idx = safeMapAt(FieldRefIds, def->FieldNames[i], 0);
                    if (idx > 0 && size_t(idx) <= def->FieldIds.size())
                        def->FieldIds[idx-1] = i;
                }
            }

            field_id = def->FieldIds[id-1];
        }
    }
    else
    {
        if (length == 10 && memcmp(n, "structname", 10) == 0)
            return -2;
        else
            field_id = def->findField(n, length);
    }

    if (field_id < 0 || field_id >= def->FieldsCount) {
        ReportFieldNameError(struct_ref, std::string(n, length).c_str(), "CFieldName");
        return -1;
    }

    return field_id;
}

void ByteCodeRunner::DoFieldName(char const *n, int length, void *idx) {
    RUNNER_RefArgsRet1(struct_ref);
    RUNNER_CheckTag(TStruct, struct_ref);

    StructDef *def = NULL;
    int field_id = LookupFieldName(struct_ref, n, length, idx, &def);

    if (field_id == -2) {
        // structname
        DiscardStackSlots(1);
        Push(def->NameU); // ALLOC
    } else if (likely(field_id >= 0)) {
        struct_ref = GetStructSlot(struct_ref, field_id);
    }
}

void ByteCodeRunner::DoSetMutableName(char const *n, int length, void *idx) {
    RUNNER_RefArgsRet2(struct_ref, val_ref);
    RUNNER_CheckTag(TStruct, struct_ref);

    StructDef *def = NULL;
    int field_id = LookupFieldName(struct_ref, n, length, idx, &def);

    if (field_id == -2)
        ReportError(InvalidArgument, "Cannot set structname");
    else if (likely(field_id >= 0))
    {
        if (likely(def->IsMutable[field_id]))
            SetStructSlot(struct_ref, field_id, val_ref);
        else
            ReportError(InvalidArgument, "Field %.*s is not mutable in %s", length, n, def->Name.c_str());
    }

    DiscardStackSlots(1);
    StackSlot::SetVoid(struct_ref);
}

void ByteCodeRunner::ReportFieldNameError(const StackSlot &struct_ref, const char *fname, const char *where)
{
    StructDef *def = safeVectorPtrAt(StructDefs, struct_ref.GetStructId());

    if (unlikely(def == NULL || def->Name.empty())) {
        ReportError(UnknownStructDefId, "Unknown struct kind: %d", struct_ref.GetStructId());
        return;
    }

    ReportError(InvalidFieldName, "Invalid field name \"%s\" for struct '%s' at [%08Xh] in %s",
                fname, def->Name.c_str(), FlowPtrToInt(struct_ref.GetRawStructPtr()), where);
}

ByteCodeRunner::CallFrame *ByteCodeRunner::CallStackPush(FlowPtr addr)
{
    if (likely(CallStack.size() < MAX_CALL_STACK))
    {
        CallFrame *pf = CallStack.push_ptr();
        pf->last_pc = addr;
        pf->last_frame = FramePointer;
        pf->last_local_end = LocalEnd;
        pf->last_closure = closurepointer;
#ifdef FLOW_DEBUGGER
        pf->impersonate_pc = ImpersonateInsn;
        pf->is_closure = false;
#endif
        return pf;
    }
    else
    {
        StackError(CallstackFull);
        return NULL;
    }
}

ByteCodeRunner::CallFrame *ByteCodeRunner::CallStackPop()
{
    if (likely(!CallStack.empty())) {
        return CallStack.pop_ptr();
    } else {
        StackError(CallstackFull, false);
        return NULL;
    }
}

void ByteCodeRunner::DoNativeCall(const StackSlot &arg_in)
{
    // Array for the native arguments. A static buffer
    // used to avoid malloc overhead on every call.
    StackSlot arg_buffer[1 + MAX_NATIVE_ARGS];

    // Stash the function reference
    StackSlot &arg = arg_buffer[0];
    arg = arg_in;

    // Lookup the native function
    NativeFunction *fn = lookupNativeFn(GetNativeFnId(arg));
    if (unlikely(fn == NULL)) {
        ReportError(InvalidNativeId, "Invalid native %d", GetNativeFnId(arg));
        return;
    }

    int num_args = fn->num_args();
#ifdef DEBUG_FLOW
    const char *name = fn->name();
#endif

    // Move the arguments to the buffer above
    unsigned caller_end = CallStack.top().last_local_end;
    if (unlikely(caller_end > DataStack.size()
                 || unsigned(num_args) > DataStack.size() - caller_end))
    {
        StackError(DatastackFull, false);
        return;
    }

    if (NativeCallDepth >= MAX_NATIVE_CALLS)
    {
        StackError(CallstackFull, true);
        return;
    }

    FramePointer -= num_args;
    LocalEnd = FramePointer;
    memcpy(arg_buffer+1, DataStack.pop_ptr(num_args), sizeof(StackSlot)*num_args);

    // Register a local root for the arg buffer (and the function reference)
    LocalRootDefinition arg_buffer_root(this, num_args+1, arg_buffer);
    (void)&arg_buffer_root;

    // Tag for debugging:
    CallFrame *tag_frame = CallStackPush(fn->debug_token_);
    if (unlikely(!tag_frame))
        return;

    LastInstructionPtr = NativeReturnInsn;

#ifdef DEBUG_FLOW
    // Save stack positions for control
    unsigned sp_save = DataStack.size();
    unsigned cp_save = CallStack.size();
#endif

    NativeCallDepth++;

    // Invoke the function
    StackSlot retval = (CurNativeFn = fn)->func_(this, arg_buffer+1); // ALLOC

    NativeCallDepth--;

    if (unlikely(IsErrorReported()))
        return;

#ifdef FLOW_TIME_PROFILING
    if (unlikely(ProfileTimeCount))
        ProfileTimeEvent();
#endif

#ifdef DEBUG_FLOW
    // Verify stack discipline
    if (unlikely(cp_save != CallStack.size())) {
        int delta = (CallStack.size() - cp_save);
        ReportError(StackCorruption, "Call stack position changed in call to %s: added %d slots.",
                    name, delta);
        CallStack.resize(cp_save);
    }

    if (unlikely(sp_save != DataStack.size())) {
        int delta = (DataStack.size() - sp_save);
        // Note: forgetting to return a value is reported as using 1 additional argument.
        ReportError(StackCorruption, "Native function %s expected to use %d args; actually used %d.",
                    name, num_args, num_args-delta);
        DataStack.resize(sp_save);
    }
#endif

    // Push the return value
    DataStack.push_back(retval);

    // Return immediately
    CallFrame *frame = CallStack.pop_ptr(2);
    if (unlikely(!IsInstructionStart(frame->last_pc))) {
        ReportError(InvalidCall, "Invalid native return instruction address");
        return;
    }
    Code.SetPosition(frame->last_pc);
    FramePointer = frame->last_frame;
    LocalEnd = frame->last_local_end;
    closurepointer = frame->last_closure;

#ifdef FLOW_DEBUGGER
    ImpersonateInsn = frame->impersonate_pc;

    if (unlikely(DbgReturnTrap))
    {
        if (DebuggerPtr)
            DebuggerPtr->onReturnTrap(Code.GetPosition());
    }
#endif
}

inline void ByteCodeRunner::DoCall()
{
    if (unlikely(!HasOperands(1))) {
        StackError(DatastackFull, false);
        return;
    }

#ifdef FLOW_DEBUGGER
    if (unlikely(DbgCallTrap))
    {
        if (DebuggerPtr)
            DebuggerPtr->onCallTrap(LastInstructionPtr, false);
    }
#endif

    const StackSlot arg = DataStack.top();
    FlowPtr target = MakeFlowPtr(0);
    if (arg.IsFlowCode()) {
        target = GetCodePointer(arg);
        if (unlikely(!IsCallableAddress(target))) {
            ReportError(InvalidCall, "Invalid callable address: %08x", FlowPtrToInt(target));
            return;
        }
    }

    CallFrame *frame = CallStackPush(Code.GetPosition());
    if (unlikely(!frame))
        return;

    DiscardStackSlots(1);
    FramePointer = LocalEnd = DataStack.size();
#ifdef FLOW_DEBUGGER
    ImpersonateInsn = MakeFlowPtr(0);
#endif

    // None of these allocate except native:
    switch (arg.slot_private.Tag)
    {
    case (StackSlot::TAG_FLOWCODE):
        closurepointer = MakeFlowPtr(0);
        Code.SetPosition(LastInstructionPtr = target);
        break;
    case (StackSlot::TAG_FLOWCODE|StackSlot::TAG_SIGN):
#ifdef FLOW_DEBUGGER
        frame->is_closure = true;
#endif
        closurepointer = arg.GetClosureDataPtr();
        Code.SetPosition(LastInstructionPtr = target);
        break;
    case (StackSlot::TAG_NATIVEFN):
    case (StackSlot::TAG_NATIVEFN|StackSlot::TAG_SIGN):
        DoNativeCall(arg);
        break;
    default:
        // Undo stack changes:
        FramePointer = frame->last_frame;
        LocalEnd = frame->last_local_end;
        CallStackPop();
        DataStack.push_ptr(1);
        ReportError(InvalidCall, "Not callable tag: %02x", arg.GetType());
    }
}

inline bool ByteCodeRunner::DoTailCall(int locals)
{
    if (unlikely(CallStack.empty() || !HasOperands(1))) {
        ReportError(StackCorruption, "Missing tail call frame or callable");
        return true;
    }
    // Peek without popping the closure type
    StackSlot &arg = DataStack.top();

    if (arg.IsCodePointer())
    {
        if (unlikely(unsigned(locals) >= DataStack.size() - LocalEnd)) {
            ReportError(StackCorruption, "Invalid tail call argument count");
            return true;
        }
        // This is our guy! We can do tail calls of this stuff
#ifdef FLOW_DEBUGGER
        if (unlikely(DbgCallTrap))
        {
            if (DebuggerPtr)
                DebuggerPtr->onCallTrap(LastInstructionPtr, true);
        }

        if (unlikely(CallStack.top().is_closure))
        {
            ReportError(StackCorruption, "Tail call inside closure.");
            return true;
        }

        ImpersonateInsn = MakeFlowPtr(0);
#endif

        // Get rid of the code address
        FlowPtr code_addr = arg.GetCodePtr();
        if (unlikely(!IsCallableAddress(code_addr))) {
            ReportError(InvalidCall, "Invalid callable address: %08x", FlowPtrToInt(code_addr));
            return true;
        }
        DiscardStackSlots(1);

        // OK, move the arguments down to the previous frame, which we are going to reuse
        if (locals)
            memmove(&DataStack[FramePointer], &DataStack[DataStack.size()-locals], locals * STACK_SLOT_SIZE);

        // Fix the frame up so that Treservelocals in the function itself will make this the reuse
        FramePointer += locals;
        DataStack.resize(FramePointer);
        LocalEnd = FramePointer;
        closurepointer = MakeFlowPtr(0);

        // And then go!
        Code.SetPosition(code_addr);

        return true;
    } else {
        return false;
    }
}

void ByteCodeRunner::PushDataStackSlot(int offset)
{
    unsigned size = DataStack.size();

    if (likely(size < MAX_DATA_STACK && unsigned(offset) < size))
    {
        // Must do in two phases in case the stack buffer is reallocated
        StackSlot *dest = DataStack.push_ptr();
        *dest = DataStack[offset];
    }
    else
    {
        if (unsigned(offset) >= size)
            ReportError(InvalidArgument, "Trying to push an invalid data stack index: %d", offset);
        else
            StackError(DatastackFull);
    }
}

// An instruction that takes a fixed number of values must find them above the
// frame's locals, so malformed bytecode cannot read or overwrite below them.
// Used directly in a case of the opcode switch: break leaves the switch.
#define RUNNER_NeedOperands(count) \
    if (unlikely(!HasOperands(count))) { \
        ReportError(StackCorruption, "Not enough operands for opcode %02Xh", unsigned(opcode)); \
        break; \
    }

#if !COMPILED

FlowPtr ByteCodeRunner::getLastCodeAddress() {
    return Code.GetLastAddr();
}

void ByteCodeRunner::run() try
{
    /* NOTE: Instruction implementations in this function
             use some low-level optimizations that may be
             invalidated by Allocate. Therefore, all lines
             that may result in it being called must be
             commented as // ALLOC

             Namely, the code assumes that between potential
             allocation (and therefore gc) sites, it can do
             whatever it pleases with pointers to flow memory.
             This obviously requires precise understanding
             of the location of said sites. For example, see
             the implementation of CPlus for strings.
    */

    while (likely(LastError == NoError))
    {
        FlowPtr cur_insn = Code.GetPosition();

        LastInstructionPtr = cur_insn;

#if defined(FLOW_INSTRUCTION_PROFILING) || defined(FLOW_DEBUGGER)
#ifdef FLOW_INSTRUCTION_PROFILING
        if (unlikely(++InstructionCount == ProfileICBarrier))
#else
        if (unlikely(DbgInsnTrap))
#endif
            ProfileICEvent(false);
#endif

        unsigned opcode = static_cast<uint8_t>(Code.ReadByte());
#else
void ByteCodeRunner::runOpcode(OpCode opcode) try {
#endif
    reparse_breakpoint:
        switch (opcode)
        {
        case CTailCall:
            if (!DoTailCall(Code.ReadInt31())) {
            	DoCall();
            }
            break;
        case CCall:
            DoCall(); // CALL->ALLOC
            break;
        case CLast:
            return;
        case CUncaughtSwitch:
            ReportError(UncaughtSwitch, "Unexpected case in switch.");
            break;
        case CVoid:
            PushVoid();
            break;
        case CBool:
            Push(StackSlot::MakeBool(Code.ReadByte()));
            break;
        case CInt:
            Push(StackSlot::MakeInt(Code.ReadInt32()));
            break;
        case CDouble:
            PushDouble(Code.ReadDouble());
            break;
        case CString:
            {
                int len = Code.ReadInt31();
                if (len)
                {
                    Push( parseUtf8( Code.ReadString(len) ) );
                }
                else
                {
                    Push(StackSlot::MakeEmptyString());
                }
                break;
            }
        case CWString:
            {
                const uint8_t len = static_cast<uint8_t>(Code.ReadByte());
                if (len)
                {
                    StackSlot str;
                    FlowPtr *ref = AllocateStringRef(&str, len);
                    if (!ref) break;
                    *ref = Code.GetPosition();
                    Push(str);
                    Code.GetWideBytes(len);
                }
                else
                {
                    Push(StackSlot::MakeEmptyString());
                }
                break;
            }
        case CArray:
            {
                int len = Code.ReadInt31();
                if (len)
                {
                    if (unlikely(!HasOperands(unsigned(len)))) {
                        StackError(DatastackFull, false);
                        break;
                    }

                    StackSlot arr = AllocateUninitializedArray(len); // ALLOC
                    if (unlikely(IsErrorReported())) break;
                    memcpy(GetArrayWritePtr(arr, len), DataStack.pop_ptr(len), len * STACK_SLOT_SIZE);
                    Push(arr);
                }
                else
                {
                    Push(StackSlot::MakeEmptyArray());
                }
                break;
            }
        case CStruct:
            {
                int id = Code.ReadInt31(); // The executable index already checked the encoded ID.
                StructDef *def = safeVectorPtrAt(StructDefs, id);
                if (unlikely(def == NULL || def->Name.empty())) {
                    ReportError(UnknownStructDefId, "Unknown struct kind: %d", id);
                    break;
                }
                if (unlikely(def->FieldsCount < 0 || !HasOperands(unsigned(def->FieldsCount)))) {
                    ReportError(StackCorruption, "Not enough operands for struct %d", id);
                    break;
                }
                // Now make an array out of all of this
                StackSlot rv = AllocateRawStruct(*def, false);
                StructSlotPack(rv, DataStack.pop_ptr(def->FieldsCount), 0, def->FieldsCount);
                Push(rv);
                break;
            }
        case CArrayGet:
            {
                RUNNER_NeedOperands(2);
                DoArrayGet();
                break;
            }
        case CGoto:
            {
                int offset = Code.ReadInt31();
                Code.SetPosition(Code.GetPosition() + offset);
                break;
            }
        case CCodePointer:
            {
                int offset = Code.ReadInt31();
                Push(StackSlot::MakeCodePointer(Code.GetPosition() + offset));
                break;
            }
        case CReturn:
            {
                DoReturn(false); // RETURN
                break;
            }
        case CClosureReturn:
            {
                DoReturn(true); // RETURN
                break;
            }
        case CNativeFn:
            {
                // Push a native pointer to code here on the stack
                int args = Code.ReadInt31();
                std::string fn = Code.ReadString();

                NativeFunction *native_fn = MakeNativeFunction(fn.c_str(), args, false);

                if (unlikely(native_fn == NULL)) {
                    ReportError(UnknownNativeName, "Unknown native: \"%s\"", fn.c_str());
                    break;
                }

                Push(AllocNativeFn(native_fn, LastInstructionPtr));
                break;
            }
        case COptionalNativeFn:
            {
                RUNNER_NeedOperands(1);
                RUNNER_RefArgsRet1(curval);
                int args = Code.ReadInt31();
                std::string fn = Code.ReadString();

                NativeFunction *native_fn = MakeNativeFunction(fn.c_str(), args, true);
                if (native_fn)
                    curval = AllocNativeFn(native_fn, LastInstructionPtr);
                break;
            }
        case CSetLocal:
            {
                int slot = Code.ReadInt31();
                if (unlikely(!HasLocal(unsigned(slot)) || !HasOperands(1))) {
                    ReportError(StackCorruption, "Invalid local assignment to slot %d", slot);
                    break;
                }
                DataStack[FramePointer + slot] = DataStack.top();
                DiscardStackSlots(1);
                break;
            }
        case CPlus:
            {
                RUNNER_NeedOperands(2);
                RUNNER_RefArgsRet2(val1, val2);
                DoPlus(val1, val2);
                DiscardStackSlots(1);
                break;
            }
        case CPlusInt:
            {
                RUNNER_NeedOperands(2);
                RUNNER_RefArgsRet2(val1, val2);
                RUNNER_CheckTag2(TInt, val1, val2);
                val1.SetIntValue(val1.GetInt() + val2.GetInt());
                DiscardStackSlots(1);
                break;
            }
        case CPlusString:
            {
                RUNNER_NeedOperands(2);
                RUNNER_RefArgsRet2(val1, val2);
                RUNNER_CheckTag2(TString, val1, val2);
                DoPlusString(val1, val2);
                DiscardStackSlots(1);
                break;
            }
        case CMinus:
            {
                RUNNER_NeedOperands(2);
                RUNNER_RefArgsRet2(val1, val2);
                DoMinus(val1, val2);
                DiscardStackSlots(1);
                break;
            }
        case CMinusInt:
            {
                RUNNER_NeedOperands(2);
                RUNNER_RefArgsRet2(val1, val2);
                RUNNER_CheckTag2(TInt, val1, val2);
                val1.SetIntValue(val1.GetInt() - val2.GetInt());
                DiscardStackSlots(1);
                break;
            }
        case CMultiply:
            {
                RUNNER_NeedOperands(2);
                RUNNER_RefArgsRet2(val1, val2);
                DoMultiply(val1, val2);
                DiscardStackSlots(1);
                break;
            }
        case CMultiplyInt:
            {
                RUNNER_NeedOperands(2);
                RUNNER_RefArgsRet2(val1, val2);
                RUNNER_CheckTag2(TInt, val1, val2);
                val1.SetIntValue(val1.GetInt() * val2.GetInt());
                DiscardStackSlots(1);
                break;
            }
        case CDivide:
            {
                RUNNER_NeedOperands(2);
                RUNNER_RefArgsRet2(val1, val2);
                DoDivide(val1, val2);
                DiscardStackSlots(1);
                break;
            }
        case CDivideInt:
            {
                RUNNER_NeedOperands(2);
                RUNNER_RefArgsRet2(val1, val2);
                RUNNER_CheckTag2(TInt, val1, val2);
                if (unlikely(val2.GetInt() == 0)) {
                    ReportError(InvalidArgument, "Integer division by zero.");
                    return;
                }
                val1.SetIntValue(val1.GetInt() / val2.GetInt());
                DiscardStackSlots(1);
                break;
            }
        case CModulo:
            {
                RUNNER_NeedOperands(2);
                RUNNER_RefArgsRet2(val1, val2);
                DoModulo(val1, val2);
                DiscardStackSlots(1);
                break;
            }
        case CModuloInt:
            {
                RUNNER_NeedOperands(2);
                RUNNER_RefArgsRet2(val1, val2);
                RUNNER_CheckTag2(TInt, val1, val2);
                if (unlikely(val2.GetInt() == 0)) {
                    ReportError(InvalidArgument, "Integer division by zero in CModuloInt.");
                    return;
                }
                val1.SetIntValue(val1.GetInt() % val2.GetInt());
                DiscardStackSlots(1);
                break;
            }
        case CNegate:
            {
                RUNNER_NeedOperands(1);
                RUNNER_RefArgsRet1(val);
                DoNegate(val);
                break;
            }
        case CNegateInt:
            {
                RUNNER_NeedOperands(1);
                RUNNER_RefArgsRet1(val1);
                RUNNER_CheckTag(TInt, val1);
                val1.SetIntValue(-val1.GetInt());
                break;
            }
        case CEqual:
            {
                RUNNER_NeedOperands(2);
                DoEqual();
                break;
            }
        case CLessThan:
            {
                RUNNER_NeedOperands(2);
                DoLessThan();
                break;
            }
        case CLessEqual:
            {
                RUNNER_NeedOperands(2);
                DoLessEqual();
                break;
            }
        case CNot:
            {
                RUNNER_NeedOperands(1);
                DoNot();
                break;
            }
        case CIfFalse:
            {
                int offset = Code.ReadInt31();
                if (unlikely(!HasOperands(1))) {
                    StackError(DatastackFull, false);
                    break;
                }
                RUNNER_RefArgs1(flag);
                RUNNER_CheckTag(TBool, flag);
                if (!flag.GetBool())
                    Code.SetPosition(Code.GetPosition() + offset);
                DiscardStackSlots(1);
                break;
            }
        case CGetGlobal:
            {
                PushDataStackSlot(Code.ReadInt31());
                break;
            }
        case CGetLocal:
            {
                int slot = Code.ReadInt31();
                if (unlikely(!HasLocal(unsigned(slot)))) {
                    ReportError(StackCorruption, "Invalid local read from slot %d", slot);
                    break;
                }
                const StackSlot value = DataStack[FramePointer + slot];
                Push(value);
                break;
            }
        case CReserveLocals:
            {
                const PackedVals *counts = reinterpret_cast<const PackedVals*>(Code.GetBytes(8));
                int ncnt = counts->pair[0], args = counts->pair[1];
                unsigned caller_end = CallStack.empty() ? 0 : CallStack.top().last_local_end;
                if (unlikely(ncnt < 0 || args < 0
                             || FramePointer != DataStack.size() || FramePointer != LocalEnd
                             || caller_end > FramePointer || unsigned(args) > FramePointer - caller_end)) {
                    ReportError(StackCorruption, "Invalid local frame reservation");
                    break;
                }
                // Allocate locals
                if (ncnt > 0) {
                    if (unlikely(MAX_DATA_STACK - DataStack.size() < unsigned(ncnt))) {
                        ReportError(DatastackFull, "Cannot reserve %d locals: stack overflow.", ncnt);
                        return;
                    }
                    memset(DataStack.push_ptr(ncnt), -1, STACK_SLOT_SIZE*ncnt);
                }
                // Eat parameters
                FramePointer -= args;
                LocalEnd = DataStack.size();
                break;
            }
        case CPop:
            {
                RUNNER_NeedOperands(1);
                DiscardStackSlots(1);
                break;
            }
        case CRefTo:
            {
                RUNNER_NeedOperands(1);
                DoRefTo();
                break;
            }
        case CDeref:
            {
                RUNNER_NeedOperands(1);
                RUNNER_RefArgsRet1(ref);
                RUNNER_CheckTag(TRefTo, ref);
                ref = Memory.GetStackSlot(ref.GetRawRefPtr());
                break;
            }
        case CSetRef:
            {
                RUNNER_NeedOperands(2);
                DoSetRef();
                break;
            }
        case CInt2Double:
            {
                RUNNER_NeedOperands(1);
                DoInt2Double();
                break;
            }
        case CInt2String:
            {
                RUNNER_NeedOperands(1);
                RUNNER_RefArgsRet1(value);
                value = DoInt2String(this, value);
                break;
            }
        case CDouble2Int:
            {
                RUNNER_NeedOperands(1);
                DoDouble2Int();
                break;
            }
        case CDouble2String:
            {
                RUNNER_NeedOperands(1);
                RUNNER_RefArgsRet1(value);
                value = DoDouble2String(this, value);
                break;
            }
        case CField:
            {
                int i = Code.ReadInt31();
                RUNNER_NeedOperands(1);
                DoField(i);
                break;
            }
        case CFieldName:
            {
                char *plen = Code.GetBytes(4);
                int len = (unsigned char)plen[0];
                RUNNER_NeedOperands(1);
                DoFieldName(Code.GetBytes(len), len, plen+2);
                break;
            }
        case CSetMutable:
            {
                int i = Code.ReadInt31();
                RUNNER_NeedOperands(2);
                DoSetMutable(i);
                break;
            }
        case CSetMutableName:
            {
                char *plen = Code.GetBytes(4);
                int len = (unsigned char)plen[0];
                RUNNER_NeedOperands(2);
                DoSetMutableName(Code.GetBytes(len), len, plen+2);
                break;
            }
        case CStructDef:
            {
                int id = Code.ReadStructId();
                std::string name = Code.ReadString();
                int n = Code.ReadStructFieldCount();
                StructDef sd;
                sd.Name = name;
                sd.NameU = parseUtf8(name);
                sd.FieldsCount = n;
                sd.CompareIdx = id;
                sd.IsMutable.resize(n);
                for (int i = 0; i < n; ++i)
                {
                    sd.FieldNames.push_back(Code.ReadString());
                    sd.FieldTypes.push_back(Code.ReadFieldType(&sd.IsMutable[i], NULL));
                }
#ifdef FLOW_COMPACT_STRUCTS
                sd.EmptyPtr = LastInstructionPtr+1;
#endif

                if (unlikely(Program != NULL))
                    ReportError(InvalidCall, "The StructDef instruction is disabled in native mode.");
                else
                    RegisterStructDef(id, sd);

                break;
            }
        case CGetFreeVar:
            {
                int n = Code.ReadInt31();
                if (unlikely(closurepointer == MakeFlowPtr(0) || n < 0
                             || n >= ClosureSlotCount(closurepointer))) {
                    ReportError(InvalidArgument, "Invalid closure variable index: %d", n);
                    break;
                }
                PushFromMemory(closurepointer + n * STACK_SLOT_SIZE);
                break;
            }
        case CDebugInfo:
            {
                std::string name = Code.ReadString();
#ifdef FLOW_NATIVE_OVERRIDES
                // Replace certain top-level functions
                if (!DebugFnList.empty() && !DataStack.empty() &&
                    DataStack.top().Type == TCodePointer)
                {
                    T_NativeOverrides::iterator it = NativeOverrides.find(DebugFnList.back());
                    if (it != NativeOverrides.end())
                    {
                         SimpleNative *fn = new SimpleNative(it->first.c_str(), it->second.second, it->second.first);
                         DataStack.top() = AllocNativeFn(fn, LastInstructionPtr-5);
                    }
                }
#endif

                DebugFnInfo[Code.GetPosition()] = name;
                DebugFnList.push_back(name);
                break;
            }
        case CClosurePointer:
            {
                int n = Code.ReadInt31();
                int offset = Code.ReadInt31();

                if (unlikely(unsigned(n) > UINT16_MAX || !HasOperands(unsigned(n)))) {
                    StackError(DatastackFull, false);
                    break;
                }

                StackSlot clos = AllocateUninitializedClosure(n, Code.GetPosition() + offset); // ALLOC
                if (unlikely(IsErrorReported())) break;
                memcpy(GetClosureWritePtr(clos, n), DataStack.pop_ptr(n), n * STACK_SLOT_SIZE);
                Push(clos);
                break;
            }
        case CSimpleSwitch:
        case CSwitch:
            {
                int cases;
                const PackedVals *table = Code.ReadSwitchTable(cases);
                if (unlikely(!HasOperands(1))) {
                    StackError(DatastackFull, false);
                    break;
                }
                const StackSlot struct_ref = DataStack.top();
                RUNNER_CheckTag(TStruct, struct_ref);

                int structId = struct_ref.GetStructId();

                // In the default case, we just eat the struct value
                DiscardStackSlots(1);

                for (int i = 0; i < cases; ++i)
                {
                    int cn = table[i].pair[0];
                    if (cn == structId)
                    {
                        // We have a hit. Let's unpack the struct on the stack.
                        int offset = table[i].pair[1];

                        if (opcode != CSimpleSwitch) {
                            int len = GetStructSize(struct_ref);
                            if (unlikely(len < 0)) {
                                ReportError(InvalidArgument, "Malformed struct object; unknown type %d", struct_ref.GetStructId());
                                return;
                            }
                            MoveStructToStack(struct_ref, len); // struct_ref overwritten
                        }
                        Code.SetPosition(Code.GetPosition() + offset);
                        break;
                    }
                }
                break;
            }

        case CBreakpoint:
            {
#ifdef FLOW_DEBUGGER
                if (BreakpointOpcodeBackup.count(cur_insn))
                {
                    if (DebuggerPtr)
                        DebuggerPtr->onBreakpointTrap(cur_insn);

                    // The debugger can change coverage or remove this breakpoint while paused.
                    opcode = safeMapAt(BreakpointOpcodeBackup, cur_insn, OpCode(Memory.GetByte(cur_insn)));
                    goto reparse_breakpoint;
                }
#endif
                ReportError(InvalidOpCode, "Invalid breakpoint");
                break;
            }

        case CCodeCoverageTrap:
            {
#ifdef FLOW_INSTRUCTION_PROFILING
                size_t offset = cur_insn - CodeStartPtr();

                if (ProfileCodeCoverage && offset < CoverageCodeBackup.size())
                {
                    opcode = (OpCode)CoverageCodeBackup[offset];
                    SetCoverageOpcode(cur_insn, OpCode(opcode));

                    ProfileDumpStack(1, CallStack, LastInstructionPtr);

                    goto reparse_breakpoint;
                }
#endif
                ReportError(InvalidOpCode, "Invalid coverage trap");
                break;
            }

        default:
            ReportError(InvalidOpCode, "Invalid OpCode %d (%02Xh)", opcode, opcode);
            break;
        } // switch

#if COMPILED
}
#else

#ifdef FLOW_TIME_PROFILING
        if (unlikely(ProfileTimeCount))
            ProfileTimeEvent();
#endif
    }// while
}
#endif
catch (const CodeMemory::DecodeError &error) {
    ReportError(InvalidOpCode, "%s", error.what());
}

int ByteCodeRunner::Compare(FlowPtr a1, FlowPtr a2)
{
    if (a1 == a2)
        return 0;
    else
        return Compare(Memory.GetStackSlot(a1), Memory.GetStackSlot(a2));
}

inline int CompareInt(int a, int b) {
    if (a == b)
        return 0;
    else
        return (a < b) ? -1 : 1;
}

int ByteCodeRunner::CompareFlowString(FlowPtr p1, int l1, FlowPtr p2, int l2) {
    if (p1 != p2) {
        // String comparison in UCS-2 format
        unsigned m = (unsigned)MIN(l1, l2);
        unicode_char *pchar1 = (unicode_char*)Memory.GetRawPointer(p1,m*FLOW_CHAR_SIZE,false);
        unicode_char *pchar2 = (unicode_char*)Memory.GetRawPointer(p2,m*FLOW_CHAR_SIZE,false);

        for (unsigned i = 0; likely(i < m); ) {
            unicode_char a = pchar1[i];
            unicode_char b = pchar2[i];
            i++;
            if (a != b)
                return (a > b) ? 1 : -1;
        }
    }

    return CompareInt(l1, l2);
}

/*
 * Deep comparison.
 */
int ByteCodeRunner::Compare(ByteCodeRunner *self, const StackSlot &slot1, const StackSlot &slot2) {
    DataTag t1 = slot1.GetType();
    DataTag t2 = slot2.GetType();

    if (unlikely(t1 != t2))
    {
        /*if ((t1 == TClosurePointer || t1 == TCodePointer || t1 == TNativeFn) &&
            (t2 == TClosurePointer || t2 == TCodePointer || t2 == TNativeFn))*/

        // It is legal to equality compare different types, but they are never identical!
        return CompareInt(t1, t2);
    }

#ifdef FLOW_INSTRUCTION_PROFILING
    // This is a complicated recursive function, so
    // expose its cost in the profile counter
    if (unlikely(++self->InstructionCount == self->ProfileICBarrier))
        self->ProfileICEvent(true);
#endif

    switch (t1) {
    case TInt:  {
        int i1 = slot1.GetInt();
        int i2 = slot2.GetInt();
        return CompareInt(i1, i2);
    }
    case TDouble: {
        FlowDouble d1 = slot1.GetDouble();
        FlowDouble d2 = slot2.GetDouble();
        if (d1 == d2) return 0;
        else if (d1 < d2) return -1;
        else return 1;
    }
    case TBool: {
        char c1 = (slot1.GetBool() ? 1 : 0);
        char c2 = (slot2.GetBool() ? 1 : 0);
        return CompareInt(c1, c2);
    }
    case TString:
        return self->CompareFlowString(
                    self->GetStringAddr(slot1), self->GetStringSize(slot1),
                    self->GetStringAddr(slot2), self->GetStringSize(slot2)
                    );

    case TArray: {
        if (slot1.GetInternalArrayPtr() == slot2.GetInternalArrayPtr())
            return 0;

        int l1 = self->GetArraySize(slot1);
        int l2 = self->GetArraySize(slot2);
        unsigned m = (unsigned)MIN(l1, l2);

        if (m != 0) {
            const StackSlot *arr1 = self->GetArraySlotPtr(slot1, m);
            const StackSlot *arr2 = self->GetArraySlotPtr(slot2, m);

            while (likely(m-- != 0))
            {
                int c = Compare(self, *arr1++, *arr2++);
                if (c != 0)
                    return c;
            }
        }

        return CompareInt(l1, l2);
    }
    case TStruct: {
        // Test types of structs
        if (slot1.GetStructId() != slot2.GetStructId())
        {
#if 1
            if (unlikely(unsigned(slot1.GetStructId()) >= self->StructSizes.size()) ||
                unlikely(unsigned(slot2.GetStructId()) >= self->StructSizes.size()))
            {
                self->ReportError(InvalidArgument, "Invalid struct id in Compare");
                return 0;
            }

            return (self->StructDefs[slot1.GetStructId()].CompareIdx <
                    self->StructDefs[slot2.GetStructId()].CompareIdx) ? -1 : 1;
#else
            return (slot1.IntValue2 < slot2.IntValue2) ? -1 : 1;
#endif
        }

        if (slot1.GetRawStructPtr() == slot2.GetRawStructPtr())
            return 0;

        int m = self->GetStructSize(slot1);
        if (unlikely(m < 0))
            self->ReportError(InvalidArgument, "Invalid struct type in compare: %d", slot1.GetStructId());

        if (m == 0) return 0;

#ifdef FLOW_COMPACT_STRUCTS
        StructDef &def = self->StructDefs[slot1.GetStructId()];
        uint8_t *p1 = (uint8_t*)self->Memory.GetRawPointer(slot1.GetRawStructPtr(),def.ByteSize,false);
        uint8_t *p2 = (uint8_t*)self->Memory.GetRawPointer(slot2.GetRawStructPtr(),def.ByteSize,false);

        for (int i = 0; likely(i < m); i++)
        {
            const FlowStructFieldDef &fd = def.FieldDefs[i];
            int c = Compare(self, fd.fn_get(p1+fd.offset,self), fd.fn_get(p2+fd.offset,self));
            if (c != 0)
                return c;
        }
#else
        StackSlot *arr1 = (StackSlot*)Memory.GetRawPointer(slot1.GetRawStructPtr(),m*STACK_SLOT_SIZE,false);
        StackSlot *arr2 = (StackSlot*)Memory.GetRawPointer(slot2.GetRawStructPtr(),m*STACK_SLOT_SIZE,false);

        while (likely(m-- > 0))
        {
            int c = Compare(self, *arr1++, *arr2++);
            if (c != 0)
                return c;
        }
#endif

        return 0;
    }
    case TRefTo: {
        return CompareInt(self->GetRefId(slot1), self->GetRefId(slot2));
    }
    case TClosurePointer: {
        return CompareInt(FlowPtrToInt(slot1.GetClosureDataPtr()), FlowPtrToInt(slot2.GetClosureDataPtr()));
    }
    case TCodePointer: {
        return CompareInt(FlowPtrToInt(slot1.GetCodePtr()), FlowPtrToInt(slot2.GetCodePtr()));
    }
    case TNative: {
        return CompareInt(slot1.GetNativeValId(), slot2.GetNativeValId());
    }
    case TCapturedFrame: {
        int c = CompareInt(FlowPtrToInt(slot1.GetCapturedFramePtr()), FlowPtrToInt(slot2.GetCapturedFramePtr()));
        if (c != 0) return c;
        return CompareInt(slot1.slot_private.AuxValue, slot2.slot_private.AuxValue);
    }
    case TNativeFn: {
        int c = CompareInt(self->GetNativeFnId(slot1), self->GetNativeFnId(slot2));
        if (c != 0) return c;
        c = CompareInt(slot1.GetSign(), slot2.GetSign());
        if (c != 0 || !slot1.GetSign()) return c;
        return CompareInt(FlowPtrToInt(slot1.GetNativeFnDataPtr()), FlowPtrToInt(slot2.GetNativeFnDataPtr()));
    }
    case TVoid: {
        return 0;
    }
    default: {
        // TODO: Implement for union
        self->ReportError(InvalidArgument, "Cannot compare tag 0x%02x", t1);
        return 0;
    }
    }
}

/*
 * Shallow comparison - only compares non-slot memory data for strings.
 */
bool ByteCodeRunner::CompareByRef(const StackSlot &slot1, const StackSlot &slot2)
{
    if (slot1.GetType() != slot2.GetType())
        return false;

    switch (slot1.GetType()) {
    case TInt:
        return slot1.GetInt() == slot2.GetInt();
    case TNative:
        return slot1.GetNativeValId() == slot2.GetNativeValId();
    case TDouble:
        return slot1.GetDouble() == slot2.GetDouble();
    case TBool:
        return slot1.GetBool() == slot2.GetBool();
    case TString:
        return CompareFlowString(GetStringAddr(slot1), GetStringSize(slot1), GetStringAddr(slot2), GetStringSize(slot2)) == 0;

    case TCodePointer:
        return slot1.GetCodePtr() == slot2.GetCodePtr();

    case TArray:
    case TRefTo:
    case TStruct:
    case TNativeFn:
    case TClosurePointer:
    case TCapturedFrame:
        return slot1.slot_private.PtrValue == slot2.slot_private.PtrValue && slot1.slot_private.AuxValue == slot2.slot_private.AuxValue;

    case TVoid:
        return true;

    default:
        // TODO: Implement for union
        ReportError(InvalidArgument, "Cannot compare tag 0x%02x", slot1.GetType());
        return false;
    }
}

/*
 * Recursively prints data. As a hack, negative max_depth is used to mean no explicit limit.
 */
bool ByteCodeRunner::PrintData(ostream &out, const StackSlot &slot, int max_depth, int max_count)
{
    DataTag tag = slot.GetType();

    if (unlikely(max_depth < -8000))
    {
        out << "... <TOO DEEP>";
        return false;
    }

    bool ok = true;

    switch (tag)
    {
    case TVoid:
        out << "{}";
        break;
    case TBool:
        out << (slot.GetBool() ? "true" : "false");
        break;
    case TInt:
        out << slot.GetInt();
        break;
    case TDouble:
        out << double2string(slot.GetDouble(), true);
        break;

    case TString:
    {
        unicode_string tmp = GetString(slot);
        if (max_count > 0 && tmp.size() > unsigned(5*max_count))
            tmp = tmp.substr(0,max_count*5) + parseUtf8("...");
        printQuotedString(out, encodeUtf8(tmp), true);
        break;
    }
    case TArray:
        {
            int len = GetArraySize(slot);

            if (max_depth == 0 && len > 0)
            {
                out << "[...]";
                return ok;
            }

            out << "[";

            for (int i = 0; i < len && ok; ++i)
            {
                if (i > 0)
                    out << ", ";

                if (max_count >= 0 && i == max_count)
                {
                    out << "...";
                    break;
                }

                ok = PrintData(out, GetArraySlot(slot, i), max_depth-1, max_count);
            }

            out << "]";
            break;
        }
    case TStruct:
        {
            int id = slot.GetStructId();
            StructDef *def = safeVectorPtrAt(StructDefs, id);
            int len = GetStructSize(slot);

            out << def->Name << "(";

            if (def->Name == "DLink")
            {
                // Avoid infinite recursion from cyclical links
                max_depth = 0;
            }

            if (max_depth == 0 && len > 0)
            {
                out << "...)";
                return ok;
            }

            for (int i = 0; i < len && ok; ++i)
            {
                if (i > 0)
                    out << ", ";

                const StackSlot &value = GetStructSlot(slot, i);
                ok = PrintData(out, value, max_depth-1, max_count);

                if (def->FieldTypes[i][0] == FTDouble && value.IsInt()) {
                        // We need a double, but get an int!
                        out << ".0";
                }
            }

            out << ")";
            break;
        }
    case TCapturedFrame:
        out << "<frame: " << AddressToFunction(slot.GetCapturedFramePtr()) << ">";
        break;
    case TCodePointer:
        out << "<fn: " << AddressToFunction(slot.GetCodePtr()) << ">";
        break;
    case TRefTo:
        if (max_depth >= 0)
        {
            out << "<ref #" << GetRefId(slot) << ": ";
            if (max_depth > 0)
                ok = PrintData(out, GetRefTarget(slot), max_depth-1, max_count);
            else
                out << "...";
            out << ">";
        }
        else
        {
            out << "ref ";
            ok = PrintData(out, GetRefTarget(slot), max_depth-1, max_count);
        }
        break;
    case TNative:
    {
        AbstractNativeValue *val = safeMapAt(NativeValues, slot.GetNativeValId(), NULL);
        out << "<native " << slot.GetNativeValId() << ": " << (val ? val->type()->name() : "?invalid?") << ">";
        break;
    }
    case TNativeFn:
    {
        NativeFunction *fn = lookupNativeFn(GetNativeFnId(slot));
        const char *name = fn ? fn->name() : "?";
        out << "<native fn " << GetNativeFnId(slot) << ": " << name << ">";
        break;
    }
    case TClosurePointer:
        out << "<closure 0x" << std::hex << FlowPtrToInt(slot.GetClosureDataPtr()) << std::dec
                    << ": " << AddressToFunction(GetCodePointer(slot)) << ">";
        break;
    default:
        out << "Unknown data-type tag 0x" << std::hex << tag << std::dec;
    }

    return ok;
}

void ByteCodeRunner::FreezeNativeFunctions(bool compact)
{
    NumFrozenNativeFNs = Natives.size();
#ifdef FLOW_COMPACT_STRUCTS
    if (compact)
        NumCompactNativeFNs = Natives.size();
#else
    assert(!compact);
#endif
}

void ByteCodeRunner::ForceGC(unsigned ensure_old_space, bool full)
{
    if (IsErrorReported()) return;
    if (NativeValueBudget < 0) {
#ifdef DEBUG_FLOW
        flow_err << "Full GC forced by native budget." << endl;
#endif
        full = true;
    }

    // Do a garbage collection pass
#ifdef FLOW_INSTRUCTION_PROFILING
    unsigned pdelta = hp - ProfileMemBarrier;
#endif

#ifdef DEBUG_FLOW
    double start_time = GetCurrentTime();
#endif

    ByteCodeRunnerNativeContext ctx(this, 0); (void)&ctx;

    bool fast_ok = false;
    GarbageCollector gc(this);

    if (!full)
        fast_ok = gc.CollectFast();

    if (!fast_ok)
    {
        if (!gc.Collect(ensure_old_space)) {
            ReportError(HeapFull, "Cannot allocate memory: live objects exceed the old-generation capacity.");
            return;
        }

        // Heuristically force full gc when too many new natives are allocated
        NativeValueBudget = gc.ComputeNativeBudget();
    }

#ifdef DEBUG_FLOW
    if (!fast_ok)
        flow_err << "FULL ";
    flow_err << "GC performed: " << (GetCurrentTime() - start_time) << " (generation " << NumFullGCs << ")" << endl;
#endif

    NumFullGCs += (fast_ok ? 1 : 1000);

#ifdef FLOW_GARBAGE_PROFILING
    if (DoProfileGarbage) {
        gc.UpdateProfileInfo();
        if (fast_ok)
            gc.PrintStats(flow_err, "", 0);
        else
        {
            gc.PrintStats(flow_err, stl_sprintf("flowprof.fullgc-%d", (NumFullGCs/1000)), LastDumpID);
            LastDumpID = NumFullGCs;
        }
    }
#endif

#ifdef FLOW_INSTRUCTION_PROFILING
    if (ProfileMemStep > 0) {
        if (pdelta > ProfileMemStep)
            pdelta = ProfileMemStep;
        ProfileMemBarrier = hp - pdelta;
    }
#endif

    if (fast_ok)
    {
        NativeValueBudget += DeleteDeadNativeVals(gc.GetLiveValues(), NativeGCGenBarrier);
    }
    else
    {
        // Delete obsolete native objects
        DeleteDeadNativeVals(gc.GetLiveValues(), 0);
        DeleteDeadNativeFuns(gc.GetLiveFunctions());
    }

    NativeGCGenBarrier = NextNativeIdx;
}

int ByteCodeRunner::DeleteDeadNativeVals(const T_LiveTable &live_vals, int valbarrier)
{
    // Remove expired native values
    T_NativeValues::iterator itv = NativeValues.begin(), itv2;

    std::vector<AbstractNativeValue*> to_delete;
    int cnt = 0;

    while (itv != NativeValues.end()) {
        if (itv->first < valbarrier || live_vals.find(itv->first) != live_vals.end())
            ++itv;
        else {
            // Flow natives are first finalized, then deleted
            FlowNativeObject *obj = itv->second->nativeObject();
            if (obj) {
                to_delete.push_back(itv->second);
                obj->flowFinalizeObject();
            }
            else
                delete itv->second;

            itv2 = itv; ++itv;
            NativeValues.erase(itv2);
            cnt++;
        }
    }

    // Delete all finalized FNOs
    for (std::vector<AbstractNativeValue*>::iterator it = to_delete.begin();
         it != to_delete.end(); ++it)
        delete *it;

    return cnt;
}

void ByteCodeRunner::DeleteDeadNativeFuns(const T_LiveTable &live_funcs)
{
    // Remove expired native functions
    for (unsigned i = NumFrozenNativeFNs; i < Natives.size(); i++) {
        if (live_funcs.find(i) != live_funcs.end())
            continue;

        // TODO: also reuse the index somehow
        delete Natives[i];
        Natives[i] = NULL;

#ifdef FLOW_JIT
        if (JitProgram)
            JitProgram->FreeNative(this, i);
#endif
    }
}

void ByteCodeRunner::NotifyHostEvent(NativeMethodHost::HostEvent type)
{
    T_NativeHosts::reverse_iterator it;;
    for (it = NativeHosts.rbegin(); it != NativeHosts.rend(); ++it)
        (*it)->OnHostEvent(type);

    if (type != NativeMethodHost::HostEventDeferredActionTimeout)
        RunDeferredActions();
}

void ByteCodeRunner::RunDeferredActions()
{
    if (DeferredQueueLockCount > 0) return;

    class LockDeferredNoRun {
        ByteCodeRunner *runner;
    public:
        LockDeferredNoRun(ByteCodeRunner *runner) : runner(runner) { runner->DeferredQueueLockCount++; }
        ~LockDeferredNoRun() { runner->DeferredQueueLockCount--; }
    } dlock(this);

    (void)(&dlock);

    double start = GetCurrentTime();

    do {
        while (!DeferredActionQueue.empty()) {
            if (DeferredQueueTimeout > 0 && (GetCurrentTime()-start) >= DeferredQueueTimeout) {
                NotifyHostEvent(NativeMethodHost::HostEventDeferredActionTimeout);
                return;
            }

            StackSlot slot = DeferredActionQueue.front();
            DeferredActionQueue.pop_front();

            EvalFunction(slot, 0);
        }

        NotifyHostEvent(NativeMethodHost::HostEventRunDeferredActions);
    } while (!DeferredActionQueue.empty());
}

NativeFunction *ByteCodeRunner::MakeNativeFunction(const char *name, int num_args, bool optional)
{
    // Try external hosts from latest to oldest
    T_NativeHosts::reverse_iterator it;;
    for (it = NativeHosts.rbegin(); it != NativeHosts.rend(); ++it) {
        NativeFunction *nf = (*it)->MakeNativeFunction(name, num_args);
        if (nf != NULL)
            return nf;
    }

#undef NATIVE_NAME_PREFIX
#define NATIVE_NAME_PREFIX "Native."

    TRY_USE_NATIVE_STATIC(ByteCodeRunner, println, 1);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, failWithError, 1);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, deleteNative, 1);

    TRY_USE_NATIVE_STATIC(ByteCodeRunner, mapi, 2);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, map, 2);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, iter, 2);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, iteri, 2);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, fold, 3);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, foldi, 3);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, filter, 2);

    // optional
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, elemIndex, 3);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, exists, 2);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, find, 2);

    TRY_USE_NATIVE_STATIC(ByteCodeRunner, gc, 0);

    TRY_USE_NATIVE_STATIC(ByteCodeRunner, subrange, 3);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, length, 1);
    TRY_USE_NATIVE_STATIC_NAME(ByteCodeRunner, NativeStrlen, "strlen", 1);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, strIndexOf, 2);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, strContainsAt, 3);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, strRangeIndexOf, 4);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, substring, 3);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, concat, 2);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, replace, 3);

    TRY_USE_NATIVE_STATIC(ByteCodeRunner, s2a, 1);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, string2utf8, 1);

    TRY_USE_NATIVE_STATIC(ByteCodeRunner, bitXor, 2);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, bitAnd, 2);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, bitOr, 2);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, bitUshr, 2);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, bitShl, 2);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, bitNot, 1);

    TRY_USE_NATIVE_STATIC_NAME(ByteCodeRunner, NativeTimestamp, "timestamp", 0);

    TRY_USE_NATIVE_STATIC(ByteCodeRunner, random, 0);

    TRY_USE_NATIVE_STATIC_NAME(ByteCodeRunner, NativeSrand, "srand", 1);
    TRY_USE_NATIVE_STATIC_NAME(ByteCodeRunner, NativeSin, "sin", 1);
    TRY_USE_NATIVE_STATIC_NAME(ByteCodeRunner, NativeAsin, "asin", 1);
    TRY_USE_NATIVE_STATIC_NAME(ByteCodeRunner, NativeAcos, "acos", 1);
    TRY_USE_NATIVE_STATIC_NAME(ByteCodeRunner, NativeAtan, "atan", 1);
    TRY_USE_NATIVE_STATIC_NAME(ByteCodeRunner, NativeAtan2, "atan2", 2);
    TRY_USE_NATIVE_STATIC_NAME(ByteCodeRunner, NativeExp, "exp", 1);
    TRY_USE_NATIVE_STATIC_NAME(ByteCodeRunner, NativeLog, "log", 1);

    TRY_USE_NATIVE_STATIC(ByteCodeRunner, setKeyValue, 2);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, getKeyValue, 2);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, removeKeyValue, 1);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, removeAllKeyValues, 0);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, getKeysList, 0);

    TRY_USE_NATIVE_STATIC(ByteCodeRunner, generate, 3);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, enumFromTo, 2);

    TRY_USE_NATIVE_STATIC(ByteCodeRunner, captureCallstack, 0);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, captureCallstackItem, 1);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, impersonateCallstackItem, 2);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, impersonateCallstackFn, 2);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, impersonateCallstackNone, 1);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, callstack2string, 1);
    TRY_USE_NATIVE_STATIC_NAME(ByteCodeRunner, NativePrintCallStack, "printCallstack", 0);
    TRY_USE_NATIVE_STATIC_NAME(ByteCodeRunner, NativeGetTargetName, "getTargetName", 0);

    TRY_USE_NATIVE_STATIC(ByteCodeRunner, toLowerCase, 1);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, toUpperCase, 1);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, toString, 1);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, makeStructValue, 3);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, extractStructArguments, 1);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, getDataTagForValue, 1);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, getFileContent, 1);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, getFileContentBinary, 1);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, readPackedFile, 1);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, copyFile, 2);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, setFileContent, 2);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, setFileContentUTF16, 2);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, setFileContentBinary, 2);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, setFileContentBytes, 2);

    TRY_USE_NATIVE_STATIC(ByteCodeRunner, getBytecodeFilename, 0);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, loaderUrl, 0);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, getUrlParameter, 1);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, getAllUrlParameters, 0);

    TRY_USE_NATIVE_STATIC(ByteCodeRunner, fromCharCode, 1);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, string2time, 1);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, time2string, 1);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, utc2local, 1);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, local2utc, 1);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, dayOfWeek, 3);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, number2double, 1);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, getCharCodeAt, 2);

    TRY_USE_NATIVE_STATIC(ByteCodeRunner, list2array, 1);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, list2string, 1);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, isArray, 1);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, isSameStructType, 2);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, isSameObj, 2);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, iteriUntil, 2);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, toBinary, 1);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, fromBinary, 3);
    TRY_USE_NATIVE_STATIC_NAME(ByteCodeRunner, fromBinary2, "fromBinary", 2);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, fromBinaryWithDepth, 4);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, stringbytes2double, 1);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, stringbytes2int, 1);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, getCurrentDate, 0);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, getTotalMemoryUsed, 0);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, addCrashHandler, 1);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, addPlatformEventListener, 2);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, addCustomFileTypeHandler, 1);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, addCameraPhotoEventListener, 1);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, addCameraVideoEventListener, 1);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, addTakeAudioEventListener, 1);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, md5, 1);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, fileChecksum, 1);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, readBytes, 1);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, readUntil, 1);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, print, 1);

    // optional
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, fast_lookupTree, 2);
    TRY_USE_NATIVE_STATIC(ByteCodeRunner, fast_setTree, 3);

#undef NATIVE_NAME_PREFIX
#define NATIVE_NAME_PREFIX "FlowCrypto."

    TRY_USE_NATIVE_STATIC_NAME(ByteCodeRunner, sha256Native,   "sha256",   1);
    TRY_USE_NATIVE_STATIC_NAME(ByteCodeRunner, hmacSha256Native, "hmacSha256", 2);

#undef NATIVE_NAME_PREFIX
#define NATIVE_NAME_PREFIX "HttpSupport."

    TRY_USE_NATIVE_STATIC(ByteCodeRunner, preloadMediaUrl, 3);

    if (optional)
        return NULL;

    // TODO: restrict
#ifdef DEBUG_FLOW
    flow_err << "Substituting a stub for: " << name << " (" << num_args << " args)" << endl;
#endif
    return new StubNative(strdup(name), num_args);
}

void ByteCodeRunner::RunMain()
{
    if (!CallStack.empty() ||
        !DataStack.empty() ||
        Code.GetPosition() != MakeFlowPtr(0) ||
        IsErrorReported())
    {
        ReportError(InvalidCall, "Cannot RunMain: ByteCodeRunner has already been executing code.");
        return;
    }

#ifdef FLOW_TIME_PROFILING
    ProfileTimeCount = 0;
#endif
#ifdef FLOW_DEBUGGER
    ImpersonateInsn = MakeFlowPtr(0);
#endif

    if (Program)
    {
        Program->onRunMain();
    }
#ifdef FLOW_JIT
    else if (JitProgram)
    {
        StackSlot fn = JitProgram->GetMainFunction();
        FastEvalFunction(&fn, 0);
    }
#endif
    else
    {
        if (!PrepareInterpreter()) return;
        run();
    }

    Code.SetPosition(NativeReturnInsn);
    LastInstructionPtr = NativeReturnInsn;
#ifdef FLOW_DEBUGGER
    ImpersonateInsn = MakeFlowPtr(0);
#endif

    RunDeferredActions();
}

StackSlot ByteCodeRunner::EvalFunction(const StackSlot &func, int args_num, ...)
{
    va_list vl;

    if (unlikely(IsErrorReported()))
        return StackSlot::MakeVoid();

    switch (func.slot_private.Tag & StackSlot::TAG_NOSIGN)
    {
    case StackSlot::TAG_NATIVEFN:
    {
        NativeFunction *p = lookupNativeFn(GetNativeFnId(func));

        if (unlikely(p == NULL)) {
            ReportError(InvalidNativeId, "Invalid native %d", GetNativeFnId(func));
            return StackSlot::MakeVoid();
        }

        if (unlikely(p->num_args_ != args_num)) {
            ReportError(InvalidNativeId, "Invalid native argument count: %d vs %d for %s", args_num, p->num_args_, p->name());
            return StackSlot::MakeVoid();
        }

        StackSlot *func_and_args = (StackSlot*)alloca((args_num+1) * sizeof(StackSlot));

        func_and_args[0] = func;

        va_start(vl, args_num);
        for (int i = 0; i < args_num; ++i)
            func_and_args[i+1] = va_arg(vl, StackSlot);
        va_end(vl);

        LocalRootDefinition arg_buffer_root(this, args_num+1, func_and_args);
        (void)&arg_buffer_root;

        return (CurNativeFn = p)->func_(this, func_and_args+1);
    }

    case StackSlot::TAG_FLOWCODE:
    {
        va_start(vl, args_num);
        for (int i = 0; i < args_num; ++i)
            Push(va_arg(vl, StackSlot));
        va_end(vl);

        if (likely(EvalFunctionStack(func, args_num)))
            return PopStackSlot();

        return StackSlot::MakeVoid();
    }

    default:
        ReportError(InvalidCall, "Not callable tag: %02x", func.GetType());
        return StackSlot::MakeVoid();
    }
}

StackSlot ByteCodeRunner::EvalFunctionArr(const StackSlot &func, int args_num, StackSlot *args)
{
    if (unlikely(IsErrorReported()))
        return StackSlot::MakeVoid();

    switch (func.slot_private.Tag & StackSlot::TAG_NOSIGN)
    {
    case StackSlot::TAG_NATIVEFN:
    {
        NativeFunction *p = lookupNativeFn(GetNativeFnId(func));

        if (unlikely(p == NULL)) {
            ReportError(InvalidNativeId, "Invalid native %d", GetNativeFnId(func));
            return StackSlot::MakeVoid();
        }

        if (unlikely(p->num_args_ != args_num)) {
            ReportError(InvalidNativeId, "Invalid native argument count: %d vs %d for %s", args_num, p->num_args_, p->name());
            return StackSlot::MakeVoid();
        }

        StackSlot *func_and_args = (StackSlot*)alloca((args_num+1) * sizeof(StackSlot));

        func_and_args[0] = func;
        memcpy(func_and_args+1, args, sizeof(StackSlot)*args_num);

        LocalRootDefinition arg_buffer_root(this, args_num+1, func_and_args);
        (void)&arg_buffer_root;

        return (CurNativeFn = p)->func_(this, func_and_args+1);
    }

    case StackSlot::TAG_FLOWCODE:
    {
        for (int i = 0; i < args_num; ++i)
            Push(args[i]);

        if (likely(EvalFunctionStack(func, args_num)))
            return PopStackSlot();

        return StackSlot::MakeVoid();
    }

    default:
        ReportError(InvalidCall, "Not callable tag: %02x", func.GetType());
        return StackSlot::MakeVoid();
    }
}

bool ByteCodeRunner::EvalFunctionStack(const StackSlot &func, int args_num)
{
    if (IsErrorReported() || !PrepareInterpreter()) return false;
#ifdef FLOW_JIT
    assert(!JitProgram);
#endif

#ifdef FLOW_TIME_PROFILING
    if (unlikely(ProfileTimeCount))
        ProfileTimeEvent();
#endif

    // At this point the flow return address must be already
    // on the stack, if any is needed.
    Code.SetPosition(NativeReturnInsn);

    // Remember the stack position for control and push args
    unsigned cur_stack_pos = DataStack.size()-args_num+1;
    unsigned cur_cstack_pos = CallStack.size();

    // Call the function
    Push(func);
    DoCall(); // NATIVE: ALLOC
    run();    // FLOW: ALLOC

    if (unlikely(IsErrorReported()))
        return false;

    // Verify stack integrity
    if (unlikely(cur_stack_pos != DataStack.size())) {
        int delta = (DataStack.size() - cur_stack_pos);
        // Note: forgetting to return a value is reported as using 1 additional argument.
        ReportError(StackCorruption, "Stack position changed in EvalFunction: added %d slots.", delta);
        DataStack.resize(cur_stack_pos);
        return false;
    }

    if (unlikely(cur_cstack_pos != CallStack.size())) {
        int delta = (CallStack.size() - cur_cstack_pos);
        ReportError(StackCorruption, "Call stack position changed in EvalFunction: added %d entries.", delta);
        CallStack.resize(cur_cstack_pos);
        return false;
    }

    return true;
}

int ByteCodeRunner::FindStructId(const std::string &name, int fields_num)
{
    int index = safeMapAt(StructNameIds, name, -1);
    if (unlikely(index < 0))
        return -1;

    unsigned dcnt = StructSizes[index];
    if (unlikely(dcnt != (unsigned)fields_num))
        return -2;

    return index;
}

StackSlot ByteCodeRunner::MakeStruct(const std::string& name, int fields_num, const StackSlot * fields)
{
    int index = safeMapAt(StructNameIds, name, -1);

    if (unlikely(index < 0)) {
        ReportError(InvalidArgument, "Unknown struct: '%s'", name.c_str());
        return StackSlot::MakeVoid();
    }

    StructDef *def = &StructDefs[index];
    if (unlikely(def->FieldsCount != fields_num)) {
        ReportError(InvalidArgument, "Struct %s has %d fields; %d found",
                            name.c_str(), def->FieldsCount, fields_num);
        return StackSlot::MakeVoid();
    }

    StackSlot arr = AllocateRawStruct(*def, false);

    for (int i = 0; i < fields_num; ++i) {
        SetStructSlot(arr, i, fields[i]);
    }

    return arr;
}

void addStackFrame(std::vector<FlowStackFrame> *vec, FlowPtr insn, unsigned stack_place,
                   unsigned frame, FlowPtr closure, FlowPtr impersonate, ExtendedDebugInfo *dbg)
{
    int idx = vec->size();

    vec->push_back(FlowStackFrame());
    FlowStackFrame &rframe = vec->back();

    rframe.index = idx;
    rframe.stack_place = stack_place;
    rframe.insn = insn;
    rframe.frame = frame;
    rframe.closure = closure;
    rframe.special_id = -1-FlowPtrToInt(insn);

    if (!dbg)
    {
        rframe.function = NULL;
        rframe.chunk = NULL;
    }
    else if (rframe.special_id < 0)
    {
        rframe.function = dbg->find_function(insn);
        rframe.chunk = dbg->find_chunk(insn);
    }

    rframe.impersonate_insn = MakeFlowPtr(0);
    rframe.impersonate_function = NULL;
    rframe.impersonate_chunk = NULL;

    if (FlowPtrToInt(impersonate) > 0)
    {
        rframe.impersonate_insn = impersonate;

        if (dbg)
        {
            rframe.impersonate_function = dbg->find_function(impersonate);
            rframe.impersonate_chunk = dbg->find_chunk(impersonate);
        }
    }
}

/*
 * Return addresses in the call stack naturally point after the call instruction.
 * This updates the address to refer to the call instruction itself when appropriate.
 */
FlowPtr ByteCodeRunner::BacktrackCall(FlowPtr val)
{
    if (val == 0 || val >= getLastCodeAddress())
        return val;

    // Backtrack calls
    char op = Memory.GetByte(val-1);
    if (op == CCall || op == CTailCall)
        return val-1;
    else
        return val;
}

void ByteCodeRunner::ParseCallStack(std::vector<FlowStackFrame> *vec, const TCallStack &CallStack, FlowPtr cur_insn, ExtendedDebugInfo *dbg)
{
    int depth = CallStack.size();

    if (!dbg) dbg = ExtDbgInfo;

    vec->clear();

#ifdef FLOW_JIT
    if (JitProgram && &CallStack == &this->CallStack)
    {
        JitProgram->ParseCallstack(vec, this);
        return;
    }
#endif

    vec->reserve(depth);

    addStackFrame(vec, cur_insn, CallStack.size(), FramePointer, closurepointer, MakeFlowPtr(0), dbg);

    for (int i = depth-1; i >= 0; i--)
    {
        const CallFrame &cframe = CallStack[i];

#ifdef FLOW_DEBUGGER
        FlowPtr impersonate = cframe.impersonate_pc;
#else
        FlowPtr impersonate = MakeFlowPtr(0);
#endif
        addStackFrame(vec, BacktrackCall(cframe.last_pc), i, cframe.last_frame, cframe.last_closure, impersonate, dbg);
    }
}

void ByteCodeRunner::PrintCallStack(ostream &out, bool with_args)
{
    std::vector<FlowStackFrame> frames;
    ParseCallStack(&frames, CallStack, LastInstructionPtr);
    for (size_t i = 0; i < frames.size(); i++)
        PrintCallStackLine(out, frames[i], with_args);
#ifdef FLOW_JIT
    if (JitProgram) {
        out << "Run with --no-jit to get line numbers in this callstack" << endl;
    }
#endif
}

void ByteCodeRunner::PrintCallStackLine(ostream &out, const FlowStackFrame &frame, bool with_args)
{
    out << stl_sprintf("#%-2d 0x%08x in ", frame.index, FlowPtrToInt(frame.insn));

    if (frame.impersonate_insn != MakeFlowPtr(0))
    {
        out << "~";

        if (frame.impersonate_function)
            out << frame.impersonate_function->name;
        else
            out << AddressToFunction(frame.impersonate_insn);

        ExtendedDebugInfo::ChunkEntry *chunk = frame.impersonate_chunk;
        if (chunk)
            out << " at " << chunk->line->file->name << ":" << chunk->line->line_idx;

        out << " VIA ";
    }

    if (!frame.function || frame.insn >= NativeReturnInsn)
    {
        out << AddressToFunction(frame.insn);
    }
    else
    {
        ExtendedDebugInfo::FunctionEntry *function = frame.function;

        if (!function)
            out << "?";
        else
        {
            out << function->name;

            if (with_args && !function->locals.empty() &&
                frame.frame + function->num_args <= DataStack.size())
            {
                out << " (";
                for (int i = 0; i < function->num_args; i++)
                {
                    ExtendedDebugInfo::LocalEntry *local = function->find_local(ExtendedDebugInfo::LOCAL_ARG, i);

                    if (i > 0) out << ", ";
                    if (local) out << local->name << "=";

                    PrintData(out, DataStack[frame.frame+i], 1, 3);
                }
                out << ")";
            }
        }

        if (frame.chunk)
            out << " at " << frame.chunk->line->file->name << ":" << frame.chunk->line->line_idx;
    }

    out << endl;
}

FlowPtr ByteCodeRunner::FunctionToAddress(const char * name)
{
    std::map<FlowPtr,std::string>::iterator it = DebugFnInfo.begin();

    for (; it != DebugFnInfo.end(); ++it)
    {
        if (it->second == name)
            return it->first;
    }

    return MakeFlowPtr(-1); // means not found
}

std::string ByteCodeRunner::AddressToFunction(FlowPtr pc)
{
    static std::string q("?");
    static std::string invalid("<invalid>");
    static std::string native("<native>");

    if (int(FlowPtrToInt(pc)) < 0)
        return stl_sprintf("<special %d>", -1-int(FlowPtrToInt(pc)));

#ifdef FLOW_JIT
    if (JitProgram)
        return JitProgram->AddressToFunction(pc);
#endif

    if (pc >= getLastCodeAddress())
        return invalid;
    else if (pc == NativeReturnInsn)
        return native;

    if (ExtDbgInfo)
    {
        ExtendedDebugInfo::FunctionEntry *func = ExtDbgInfo->find_function(pc);
        if (func)
            return func->name;
    }

    std::map<FlowPtr,std::string>::iterator it = mapFindLE(DebugFnInfo, pc);
    if (it != DebugFnInfo.end())
        return it->second;
    else
        return q;
}

void ByteCodeRunner::ProfileDumpStack(int samples, TCallStack &stack, FlowPtr cur_pos)
{
    if (!ProfileStream || samples <= 0) return;

    int depth = stack.size();
    unsigned *buffer = new unsigned[depth*2 + 3];
    unsigned *sbuffer = buffer+2;
    unsigned &cnt = buffer[1];

    buffer[0] = samples;
    cnt = 0;

    if (cur_pos != NativeReturnInsn)
        sbuffer[cnt++] = FlowPtrToInt(cur_pos);

    for (int i = depth-1; i >= 0; i--)
    {
#ifdef FLOW_DEBUGGER
        if (stack[i].impersonate_pc != MakeFlowPtr(0))
            sbuffer[cnt++] = FlowPtrToInt(stack[i].impersonate_pc) | 0x80000000;
#endif
        sbuffer[cnt++] = FlowPtrToInt(BacktrackCall(stack[i].last_pc));
    }

    if (cnt > 0)
    {
        if (fwrite(buffer, sizeof(unsigned), 2+cnt, ProfileStream) > 0)
            fflush(ProfileStream);
    }

    delete[] buffer;
}

#ifdef FLOW_DEBUGGER
FlowDebuggerBase::FlowDebuggerBase(ByteCodeRunner *runner) : runner(runner)
{
    assert(runner->DebuggerPtr == NULL);
    runner->DebuggerPtr = this;
    onRunnerInit();
}

FlowDebuggerBase::~FlowDebuggerBase()
{

}

void FlowDebuggerBase::onRunnerInit()
{
    insn_table.clear();
    globals.clear();
    global_vars.clear();
    structs.clear();

    if (runner->has_interpreter_code)
        runner->Disassemble(&insn_table, runner->CodeStartPtr(), runner->CodeSize());

    FlowInstruction::Map::iterator it = insn_table.begin();
    for (; it != insn_table.end(); ++it)
    {
        switch (it->second.op)
        {
        case CStructDef:
            structs[it->second.IntValue] = &it->second;
            break;
        case CDebugInfo:
            globals[it->second.StrValue] = global_vars.size();
            global_vars.push_back(it->second.StrValue);
            break;
        default:
            break;
        }
    }

    active_dbg_info = runner->ExtDbgInfo;
    if (!active_dbg_info)
    {
        active_dbg_info = &our_dbg_info;
        our_dbg_info.load_code(insn_table);
    }
}

int FlowDebuggerBase::findGlobalByName(const std::string &name)
{
    return safeMapAt(globals, name, -1);
}

FlowInstruction *FlowDebuggerBase::findStructDef(int id)
{
    return safeMapAt(structs, id, NULL);
}

void FlowDebuggerBase::onRunnerReset()
{
    insn_table.clear();
    globals.clear();
    global_vars.clear();
    structs.clear();
}

FlowPtr FlowDebuggerBase::SetBreakpoint(FlowPtr addr, bool enable)
{
    FlowInstruction::Map::iterator it = mapFindLE(insn_table, addr);
    if (it == insn_table.end()) return addr;
    addr = it->first;

    if (enable)
    {
        // The index must be built from the original opcodes before a trap is installed.
        // Removing a breakpoint only restores its saved opcode, so it does not need the index.
        if (!breakpoints().count(addr) && runner->PrepareInterpreter())
        {
            OpCode op = (OpCode)runner->Memory.GetByte(addr);
            assert(op != CBreakpoint);
            runner->BreakpointOpcodeBackup[addr] = op;
            runner->Memory.SetByte(addr, (char)CBreakpoint);
        }
    }
    else
    {
        if (breakpoints().count(addr))
        {
            OpCode op = runner->BreakpointOpcodeBackup[addr];
            runner->Memory.SetByte(addr, (char)op);
            runner->BreakpointOpcodeBackup.erase(addr);
        }
    }

    return addr;
}
#endif


#if defined(FLOW_INSTRUCTION_PROFILING) || defined(FLOW_DEBUGGER)
void ByteCodeRunner::ProfileICEvent(bool in_compare)
{
#ifdef FLOW_DEBUGGER
    if (DbgInsnTrap) {
        if (!in_compare) {
            if (DebuggerPtr)
                DebuggerPtr->onInsnTrap(LastInstructionPtr);
            else
                DbgInsnTrap = false;
        }

#ifdef FLOW_INSTRUCTION_PROFILING
        if (DbgInsnTrap)
            ProfileICBarrier = InstructionCount+1;
        else
            ProfileICBarrier = InstructionCount + ProfileICStep;
        return;
#endif
    }
#endif
#ifdef FLOW_INSTRUCTION_PROFILING
    if (ProfileICStep > 0) {
        ProfileDumpStack(ProfileICStep, CallStack, LastInstructionPtr);
        ProfileICBarrier += ProfileICStep;
    }
#endif
}
#endif

#ifdef FLOW_INSTRUCTION_PROFILING
void ByteCodeRunner::DoClaimInstructionsSpent(int amount, int special)
{
    if (special >= 0)
    {
        ByteCodeRunnerNativeContext ctx(this, special); (void)&ctx;
        DoClaimInstructionsSpent(amount, -1);
    }
    else
    {
        InstructionCount += amount;
        while (InstructionCount >= ProfileICBarrier)
            ProfileICEvent(false);
    }
}

void ByteCodeRunner::ProfileMemEvent(unsigned size, bool big)
{
    if (ProfileMemStep > 0) {
#ifdef FLOW_GARBAGE_PROFILING
        if (DoProfileGarbage)
        {
            FlowPtr obj = big ? hp_big_pos : hp;
            ProfileHeapObjects.push_back(AllocationInfo(obj, size, NumFullGCs));

            // Compute the stack size
            int ssize = CallStack.size();
            if (LastInstructionPtr != NativeReturnInsn || ssize == 0)
                ssize++;
            if (ssize > MaxGarbageStack)
                ssize = MaxGarbageStack;

            // Extract top of the stack
            AllocationInfo &newrec = ProfileHeapObjects.back();
            newrec.stack_buf.resize(ssize*sizeof(unsigned));
            unsigned *buf = (unsigned*)&newrec.stack_buf[0];
            int sidx = 0;

            if (LastInstructionPtr != NativeReturnInsn)
                buf[sidx++] = FlowPtrToInt(LastInstructionPtr);

            for (int i = CallStack.size()-1; i >= 0 && sidx < ssize; i--)
            {
                FlowPtr ptr = BacktrackCall(CallStack[i].last_pc);
#ifdef FLOW_DEBUGGER
                if (CallStack[i].impersonate_pc != MakeFlowPtr(0))
                    ptr = CallStack[i].impersonate_pc;
#endif
                buf[sidx++] = FlowPtrToInt(ptr);
            }

            if (sidx == 0)
                buf[sidx++] = FlowPtrToInt(LastInstructionPtr);

            assert(sidx == ssize);
        }
        else
#endif
        {
            unsigned delta = ProfileMemStep + (ProfileMemBarrier - hp);
            ProfileDumpStack(delta, CallStack, LastInstructionPtr);
        }

        ProfileMemBarrier = hp - ProfileMemStep;
    }
}
#endif

void ByteCodeRunner::ProfileOpenFile(const char *name)
{
    if (ProfileStream)
        fclose(ProfileStream);

    ProfileStream = fopen(name, "wb");
    if (fwrite("FLOWPROF", 8, 1, ProfileStream) > 0)
        fflush(ProfileStream);
}

#ifdef FLOW_INSTRUCTION_PROFILING
void ByteCodeRunner::BeginInstructionProfile(const char *file, unsigned step)
{
    ProfileOpenFile(file);
    ProfileICStep = step;
    ProfileICBarrier = InstructionCount + step;
}

void ByteCodeRunner::BeginMemoryProfile(const char *file, unsigned step)
{
    ProfileOpenFile(file);
    ProfileMemStep = step;
    ProfileMemBarrier = hp - step;
}

void ByteCodeRunner::BeginCoverageProfile(const char *file)
{
    if (!PrepareInterpreter()) return;
    ProfileOpenFile(file);

    if (!ProfileCodeCoverage)
    {
        ProfileCodeCoverage = true;
        size_t code_size = CodeSize();

        CoverageCodeBackup.resize(code_size);
        memcpy(CoverageCodeBackup.data(), Memory.GetRawPointer(CodeStartPtr(), code_size, false), code_size);

        // Save real opcodes; breakpoints stay on top of coverage traps.
#ifdef FLOW_DEBUGGER
        for (const auto &bp : BreakpointOpcodeBackup)
            CoverageCodeBackup[FlowPtrToInt(bp.first)] = char(bp.second);
#endif
        for (size_t i = 0; i < code_size; ++i)
            if (InstructionStarts[i]) SetCoverageOpcode(MakeFlowPtr(i), CCodeCoverageTrap);
    }
}

void ByteCodeRunner::SetCoverageOpcode(FlowPtr address, OpCode opcode)
{
#ifdef FLOW_DEBUGGER
    if (Memory.GetByte(address) == CBreakpoint) {
        BreakpointOpcodeBackup.at(address) = opcode;
        return;
    }
#endif
    Memory.SetByte(address, opcode);
}

#ifdef FLOW_GARBAGE_PROFILING
void ByteCodeRunner::BeginGarbageProfile(int stack)
{
    DoProfileGarbage = true;
    MaxGarbageStack = std::max(1,stack);
    ProfileMemStep = 1;
    ProfileMemBarrier = hp - 1;
}
#endif
#endif

#if defined(FLOW_TIME_PROFILING) || defined(FLOW_DEBUGGER)
void ByteCodeRunner::ProfileTimeEvent()
{
#ifdef FLOW_DEBUGGER
    if (DebuggerPtr) {
        ProfileTimeCount = 0;
        DebuggerPtr->onAsyncInterrupt(LastInstructionPtr);
        return;
    }
#endif
#ifdef FLOW_TIME_PROFILING
    ProfileDumpStack(ProfileGetTimeSamples(), CallStack, LastInstructionPtr);
#endif
}
#endif

#ifdef FLOW_TIME_PROFILING

#ifndef FLOW_PTHREAD
ByteCodeProfileClock::ByteCodeProfileClock(ByteCodeRunner *owner) :
    runner(owner), mutex(owner->ProfileClockMutex)
{
    // nothing
}

void ByteCodeProfileClock::run()
{
#else
void* ByteCodeRunner::ProfileClockThread(void *bcr)
{
    ByteCodeRunner *const runner = (ByteCodeRunner*)bcr;
#endif
    unsigned step;

#ifdef FLOW_PTHREAD
    {
        pthread_mutex_lock(&runner->ProfileClockMutex);
        step = runner->ProfileTimeStep;
        if (step <= 0)
            runner->ProfileClock = 0;
        pthread_mutex_unlock(&runner->ProfileClockMutex);
    }
#else
    {
        QMutexLocker lock(mutex);
        Q_UNUSED(lock);
        step = runner->ProfileTimeStep;
    }
#endif

    while (step > 0) {
        // Wait out the tick:
        usleep(step);

        // Notify the runner:
        {
#ifdef FLOW_PTHREAD
            pthread_mutex_lock(&runner->ProfileClockMutex);
#else
            QMutexLocker lock(mutex);
            Q_UNUSED(lock);
#endif
            step = runner->ProfileTimeStep;
            if (step > 0)
                runner->ProfileTimeCount++;
#ifdef FLOW_PTHREAD
            if (step <= 0)
                runner->ProfileClock = 0;
            pthread_mutex_unlock(&runner->ProfileClockMutex);
#endif
        }
    }

#ifdef FLOW_PTHREAD
	return NULL;
#endif
}

int ByteCodeRunner::ProfileGetTimeSamples()
{
    if (ProfileTimeStep > 0) {
        unsigned delta;

#ifdef FLOW_PTHREAD
        {
            pthread_mutex_lock(&ProfileClockMutex);
            delta = ProfileTimeCount;
            ProfileTimeCount = 0;
            pthread_mutex_unlock(&ProfileClockMutex);
        }
#else
        {
            QMutexLocker lock(ProfileClockMutex);
            Q_UNUSED(lock);
            delta = ProfileTimeCount;
            ProfileTimeCount = 0;
        }
#endif

        if (delta > 0)
            return delta * ProfileTimeStep;
    } else {
        ProfileTimeCount = 0;
    }

    return 0;
}

void ByteCodeRunner::BeginTimeProfile(const char *file, unsigned step)
{
#ifdef FLOW_DEBUGGER
    if (DebuggerPtr)
        return;
#endif

    ProfileOpenFile(file);
    ProfileTimeStep = step;
    ProfileTimeCount = 0;

    if (step > 0) {
#ifdef FLOW_PTHREAD
        pthread_mutex_lock(&ProfileClockMutex);
        if (!ProfileClock)
            pthread_create(&ProfileClock, NULL, ProfileClockThread, this);
        pthread_mutex_unlock(&ProfileClockMutex);
#else
        ProfileClockMutex = new QMutex();
        ProfileClock = new ByteCodeProfileClock(this);
        ProfileClock->start();
#endif
    }
}

void FlowStackSnapshot::doClaimTime(int code)
{
    ByteCodeRunner *runner = getFlowRunner();
    runner->ProfileDumpStack(runner->ProfileGetTimeSamples(), CallStack, ByteCodeRunnerNativeContext::MakeTag(code));
}
#endif
