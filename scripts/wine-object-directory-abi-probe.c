/* Build with x86_64-w64-mingw32-clang -O2 wine-object-directory-abi-probe.c.
 * Run the resulting executable in an isolated Wine prefix. The wide prototype
 * deliberately puts nonzero upper bits in the Windows ABI argument slot,
 * while the low BOOLEAN byte stays zero. The API must read only that byte.
 */
#include <windows.h>
#include <winternl.h>
#include <stdio.h>

typedef NTSTATUS (NTAPI *make_directory)(PHANDLE, ACCESS_MASK, POBJECT_ATTRIBUTES);
typedef NTSTATUS (NTAPI *make_event)(PHANDLE, ACCESS_MASK, POBJECT_ATTRIBUTES, ULONG, BOOLEAN);
typedef NTSTATUS (NTAPI *query_directory)(HANDLE, PVOID, ULONG, BOOLEAN, BOOLEAN, PULONG, PULONG);
typedef NTSTATUS (NTAPI *query_directory_registers)(HANDLE, PVOID, ULONG, ULONG, ULONG, PULONG, PULONG);
struct directory_entry { UNICODE_STRING name, type; };

static void init_attributes(OBJECT_ATTRIBUTES *attrs, UNICODE_STRING *name, PWSTR value, HANDLE root)
{
    size_t bytes = wcslen(value) * sizeof(WCHAR);
    *name = (UNICODE_STRING){(USHORT)bytes, (USHORT)(bytes + sizeof(WCHAR)), value};
    *attrs = (OBJECT_ATTRIBUTES){.Length=sizeof(*attrs), .ObjectName=name, .RootDirectory=root};
}

static NTSTATUS query(query_directory query_fn, HANDLE dir, const char *label, ULONG bytes,
                      BOOLEAN single, BOOLEAN restart, ULONG *position)
{
    union { struct directory_entry align; unsigned char data[4096]; } buffer;
    ULONG used=0xdeadbeef;
    ULONG before=*position;
    memset(buffer.data, 0xcc, sizeof(buffer.data));
    NTSTATUS result=query_fn(dir, buffer.data, bytes, single, restart, position, &used);
    printf("%s: status=%08lx context=%lu->%lu size=%lu\n", label, (unsigned long)(ULONG)result,
           (unsigned long)before,(unsigned long)*position,(unsigned long)used);
    return result;
}

int main(void)
{
    HMODULE ntdll=GetModuleHandleW(L"ntdll.dll");
    make_directory create=(make_directory)GetProcAddress(ntdll,"NtCreateDirectoryObject");
    make_event event=(make_event)GetProcAddress(ntdll,"NtCreateEvent");
    query_directory get=(query_directory)GetProcAddress(ntdll,"NtQueryDirectoryObject");
    if (!create || !event || !get) return 2;
    HANDLE dir=NULL, a=NULL, b=NULL;
    WCHAR path[100];
    swprintf(path,100,L"\\BaseNamedObjects\\ChampagneDirectoryProbe-%lu",(unsigned long)GetCurrentProcessId());
    OBJECT_ATTRIBUTES attrs;
    UNICODE_STRING name;
    init_attributes(&attrs,&name,path,NULL);
    NTSTATUS status=create(&dir,0xf000f,&attrs);
    if (status < 0) { printf("Create object directory: %08lx\n",(unsigned long)(ULONG)status);return 3; }
    WCHAR first[]=L"Alpha",second[]=L"Beta";
    init_attributes(&attrs,&name,first,dir);
    if (event(&a,EVENT_ALL_ACCESS,&attrs,0,FALSE)<0) return 4;
    init_attributes(&attrs,&name,second,dir);
    if (event(&b,EVENT_ALL_ACCESS,&attrs,0,FALSE)<0) return 4;
    ULONG pos=0xdeadbeef;
    query(get,dir,"multi-entry short",sizeof(struct directory_entry),FALSE,TRUE,&pos);
    query(get,dir,"single-entry short",sizeof(struct directory_entry),TRUE,TRUE,&pos);
    query(get,dir,"first single entry",4096,TRUE,TRUE,&pos);
    query(get,dir,"second single entry",4096,TRUE,FALSE,&pos);
    query(get,dir,"end of single entries",4096,TRUE,FALSE,&pos);
    query(get,dir,"full enumeration",4096,FALSE,TRUE,&pos);
    query(get,dir,"end of full enumeration",4096,FALSE,FALSE,&pos);
    query_directory_registers register_query=(query_directory_registers)GetProcAddress(ntdll,"NtQueryDirectoryObject");
    struct directory_entry results[128];
    ULONG used=0;
    pos=1;
    status=register_query(dir,results,sizeof(results),1,0x00c9e600,&pos,&used);
    printf("restart byte zero, upper bits set: status=%08lx cursor=%lu (expected 2)\n",
           (unsigned long)(ULONG)status,(unsigned long)pos);
    BOOL passed=(status==0 && pos==2);
    pos=0;
    status=register_query(dir,results,sizeof(results),0x00c9e600,1,&pos,&used);
    printf("single-entry byte zero, upper bits set: status=%08lx cursor=%lu (expected 2)\n",
           (unsigned long)(ULONG)status,(unsigned long)pos);
    passed=passed && (status==0 && pos==2);
    CloseHandle(b); CloseHandle(a); CloseHandle(dir);
    return passed ? 0 : 1;
}
