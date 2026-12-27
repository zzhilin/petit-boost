import Foundation

extension Known {
    /// The program files of the game version this Petit Boost was made for, as `--programs` lists them: name, when it
    /// was built and its size, its version, and what it asks for that Petit Mac 0.2.5 (Wine 11.0, DXMT 0.81) doesn't
    /// have. The game runs with all of this, so none of it speaks against a later version. "Empty" functions are known
    /// to Wine by name only, and "later" ones are looked for only when they are used. After checking a new version of
    /// the game, put the new list here (see Docs/development.md).
    static let programs: [Program] = list.split(separator: "\n").compactMap(Program.init(line:))

    private static let list = #"""
        GFSDK_Aftermath_Lib.x64.dll | 6916b1b6 594000 2.26.0.0
        GameAssembly.dll | 6af60828 158a3000 -
        HoYoKProtect.sys | 691fe773 3e5000 3.1.2025.1119 | hal.dll!KeStallExecutionProcessor (empty), ntoskrnl.exe!ExAcquireRundownProtection (empty), ntoskrnl.exe!ExEnterCriticalRegionAndAcquireResourceExclusive, ntoskrnl.exe!ExEnterCriticalRegionAndAcquireResourceShared, ntoskrnl.exe!ExEnumHandleTable (empty), ntoskrnl.exe!ExInitializeRundownProtection (empty), ntoskrnl.exe!ExReleaseResourceAndLeaveCriticalRegion, ntoskrnl.exe!ExReleaseRundownProtection (empty), ntoskrnl.exe!ExWaitForRundownProtectionRelease (empty), ntoskrnl.exe!IoEnumerateDeviceObjectList (empty), ntoskrnl.exe!IoQueryFileDosDeviceName (empty), ntoskrnl.exe!IoThreadToProcess (empty), ntoskrnl.exe!IoUnregisterPlugPlayNotificationEx, ntoskrnl.exe!IoVolumeDeviceToDosName (empty), ntoskrnl.exe!KdDebuggerNotPresent (empty), ntoskrnl.exe!KeAcquireQueuedSpinLock, ntoskrnl.exe!KeCapturePersistentThreadState (empty), ntoskrnl.exe!KeQueryPrcbAddress, ntoskrnl.exe!KeReleaseQueuedSpinLock, ntoskrnl.exe!KeRemoveQueueDpc (empty), ntoskrnl.exe!MmAllocateMappingAddress (empty), ntoskrnl.exe!MmFreeMappingAddress (empty), ntoskrnl.exe!MmGetPhysicalMemoryRanges (empty), ntoskrnl.exe!MmGetVirtualForPhysical (empty), ntoskrnl.exe!MmHighestUserAddress (empty), ntoskrnl.exe!MmSystemRangeStart (empty), ntoskrnl.exe!MmUserProbeAddress (empty), ntoskrnl.exe!PsDereferencePrimaryToken (empty), ntoskrnl.exe!PsGetProcessExitStatus (empty), ntoskrnl.exe!PsGetProcessImageFileName (empty), ntoskrnl.exe!PsGetProcessPeb (empty), ntoskrnl.exe!PsGetThreadProcess (empty), ntoskrnl.exe!PsIsThreadTerminating (empty), ntoskrnl.exe!PsReferencePrimaryToken (empty), ntoskrnl.exe!RtlEnumerateGenericTableAvl (empty), ntoskrnl.exe!SeQueryInformationToken (empty), wdfldr.sys
        KProtect.sys | 678728fa 3ab000 3.1.2024.919 | hal.dll!KeStallExecutionProcessor (empty), ntoskrnl.exe!ExAcquireRundownProtection (empty), ntoskrnl.exe!ExEnterCriticalRegionAndAcquireResourceExclusive, ntoskrnl.exe!ExEnterCriticalRegionAndAcquireResourceShared, ntoskrnl.exe!ExEnumHandleTable (empty), ntoskrnl.exe!ExInitializeRundownProtection (empty), ntoskrnl.exe!ExReleaseResourceAndLeaveCriticalRegion, ntoskrnl.exe!ExReleaseRundownProtection (empty), ntoskrnl.exe!ExWaitForRundownProtectionRelease (empty), ntoskrnl.exe!IoEnumerateDeviceObjectList (empty), ntoskrnl.exe!IoQueryFileDosDeviceName (empty), ntoskrnl.exe!IoThreadToProcess (empty), ntoskrnl.exe!IoUnregisterPlugPlayNotificationEx, ntoskrnl.exe!IoVolumeDeviceToDosName (empty), ntoskrnl.exe!KdDebuggerNotPresent (empty), ntoskrnl.exe!KeAcquireQueuedSpinLock, ntoskrnl.exe!KeQueryPrcbAddress, ntoskrnl.exe!KeReleaseQueuedSpinLock, ntoskrnl.exe!KeRemoveQueueDpc (empty), ntoskrnl.exe!MmAllocateMappingAddress (empty), ntoskrnl.exe!MmFreeMappingAddress (empty), ntoskrnl.exe!MmGetPhysicalMemoryRanges (empty), ntoskrnl.exe!MmGetVirtualForPhysical (empty), ntoskrnl.exe!MmHighestUserAddress (empty), ntoskrnl.exe!MmSystemRangeStart (empty), ntoskrnl.exe!MmUserProbeAddress (empty), ntoskrnl.exe!PsDereferencePrimaryToken (empty), ntoskrnl.exe!PsGetProcessExitStatus (empty), ntoskrnl.exe!PsGetProcessImageFileName (empty), ntoskrnl.exe!PsGetProcessPeb (empty), ntoskrnl.exe!PsGetThreadProcess (empty), ntoskrnl.exe!PsIsThreadTerminating (empty), ntoskrnl.exe!PsReferencePrimaryToken (empty), ntoskrnl.exe!RtlEnumerateGenericTableAvl (empty), ntoskrnl.exe!SeQueryInformationToken (empty), wdfldr.sys
        PetitPlanet.exe | 6af60baf 47000 2022.3.43.0
        UnityCrashHandler64.exe | 6af44347 fa000 -
        UnityPlayer.dll | 6af445c6 20b6000 2022.3.43.0
        VMProtectSDK64.dll | 5c920693 22000 -
        baselib.dll | 6af44339 3f000 -
        mhypbase.dll | 6a88017a 1994000 1.0.1.1
        nvngx_dlss.dll | 68437e60 2ee1000 310.3.0.0
        projectpbase.dll | 678f89cf 17a1000 1.0.1.1
        Plugins/APM4webCrashH.dll | 6810767d 25b000 2.40.0.9
        Plugins/APM4webCrashR.exe | 68107663 1c7000 2.40.0.9
        Plugins/AccountPlatNative.dll | 6aa14ece 92f000 2.55.0.156
        Plugins/AkUnitySoundEngine.dll | 69ba352b 348000 -
        Plugins/Astrolabe.dll | 6ad40f7f 29d000 -
        Plugins/GfxPluginHoYoChannel.dll | 6acef31e 36000 1.4.0.365
        Plugins/HYPass.dll | 6ab10b32 5a6000 1.20.0.1401
        Plugins/HoYoChannel.dll | 6acef398 14b000 1.4.0.365 | later eossdk-win64-shipping.dll, later microsoft.xbox.services.gdk.c.thunks.dll, later play_pc_sdk.dll, later steam_api64.dll
        Plugins/HoYoNetworkSDK.dll | 64e80995 a1000 -
        Plugins/HoYoSDKNetworkFallback.dll | 685ceb2f 2ac000 -
        Plugins/MiHoYoMTRSDK.dll | 66b583c7 d1000 -
        Plugins/MiHoYoSDKUploader.dll | 6304c24f 447000 -
        Plugins/NamedPipeClient.dll | 609e0159 49000 3.9.0.513
        Plugins/WwiseProjectDatabase.dll | 69ba1ac3 dd000 -
        Plugins/ZFEmbedWeb.dll | 6a46227f c1000 1.0.0.148
        Plugins/ZFGameBrowser.exe | 6a46228c de000 -
        Plugins/ZFProxyWeb.dll | 6a462292 72000 1.0.0.148
        Plugins/chrome_elf.dll | 62571e07 131000 100.0.4896.127
        Plugins/crashreport.exe | 6ad40f64 20a000 2.55.0.11
        Plugins/cri_mana_vpx.dll | 683e5340 22c000 -
        Plugins/cri_ware_unity.dll | 684aa5d1 54b000 -
        Plugins/d3dcompiler_47.dll | 14c94c2d 4b2000 10.0.20348.1
        Plugins/discord_partner_sdk.dll | 6a6918c5 bfd000 - | qwave.dll!QOSRemoveSocketFromFlow (empty)
        Plugins/hygzstd.dll | 6ac8a764 30000 -
        Plugins/kcp.dll | 5b6e5c09 2a000 -
        Plugins/kcpnet.dll | 6ac8e750 12f000 -
        Plugins/libEGL.dll | 62571e07 6e000 2.1.17981.0
        Plugins/libGLESv2.dll | 62571e07 612000 2.1.17981.0
        Plugins/libHttpClient.GDK.dll | 66ede005 3f000 1.0.2409.20003 | xcurl.dll
        Plugins/lib_burst_generated.dll | 6af5eb93 4b000 -
        Plugins/mailbox.dll | 6311c0a2 7000 0.0.0.0
        Plugins/sophon.dll | 67234e58 a65000 2.11.1.136
        Plugins/telemetry.dll | 665000e4 948000 2.1.0.14
        Plugins/vk_swiftshader.dll | 62571e07 3e5000 5.0.0.1
        Plugins/vulkan-1.dll | 62571e07 d0000 1.0.1111.2222
        Plugins/xlua.dll | 68ca70cb a5000 -
        Plugins/zf_cef.dll | 62571e07 a348000 100.0.24.0 | esent.dll!JetAttachDatabase2W (empty), esent.dll!JetBeginSessionW (empty), esent.dll!JetCloseTable (empty), esent.dll!JetCreateInstanceW (empty), esent.dll!JetGetTableColumnInfoW (empty), esent.dll!JetInit (empty), esent.dll!JetMove (empty), esent.dll!JetOpenDatabaseW (empty), esent.dll!JetOpenTableW (empty), esent.dll!JetRetrieveColumn (empty), esent.dll!JetSetSystemParameterW (empty), esent.dll!JetTerm (empty), later bluetoothapis.dll!BluetoothGATTGetCharacteristicValue (empty), later bluetoothapis.dll!BluetoothGATTGetDescriptors (empty), later bluetoothapis.dll!BluetoothGATTRegisterEvent (empty), later bluetoothapis.dll!BluetoothGATTSetCharacteristicValue (empty), later bluetoothapis.dll!BluetoothGATTSetDescriptorValue (empty), later bluetoothapis.dll!BluetoothGATTUnregisterEvent (empty), later mf.dll!MFCreateDeviceSource (empty), later mfplat.dll!MFCreateMediaBufferWrapper (empty), later ndfapi.dll, later powrprof.dll!PowerReadACValue, later winusb.dll!WinUsb_ControlTransfer (empty), later winusb.dll!WinUsb_GetAssociatedInterface (empty), later winusb.dll!WinUsb_GetOverlappedResult (empty), later winusb.dll!WinUsb_Initialize (empty), later winusb.dll!WinUsb_ReadPipe (empty), later winusb.dll!WinUsb_ResetPipe (empty), later winusb.dll!WinUsb_SetCurrentAlternateSetting (empty), later winusb.dll!WinUsb_WritePipe (empty), propsys.dll!VariantCompare (empty), wevtapi.dll!EvtRender (empty)
        """#
}
