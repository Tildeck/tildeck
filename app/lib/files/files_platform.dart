import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';

import '../local/local_names.dart';
import '../local/windows_shell.dart';
import '../settings/device_settings.dart';
import 'document_store.dart';
import 'entry.dart';
import 'file_store.dart';
import 'transfers.dart';

export 'document_store.dart' show Chosen, Shared;

typedef DownloadPlace = ({FileStore store, String folder, String label});

class FilesPlatform {
  const FilesPlatform();

  bool get isAndroid => Platform.isAndroid;

  bool get hasLocalFiles => !Platform.isAndroid && !Platform.isIOS;

  bool get opensPrograms => hasLocalFiles;

  Future<Chosen?> filesToUpload() async {
    if (isAndroid) {
      final picked = await DocumentStore.pickFiles();
      return picked == null ? null : (store: picked.$1, entries: picked.$2);
    }
    final paths = [for (final file in await FilePicker.pickFiles()) ?file.path];
    return paths.isEmpty ? null : localChoice(paths);
  }

  Future<Chosen?> folderToUpload() async {
    if (isAndroid) {
      final picked = await DocumentStore.pickFolder();
      return picked == null ? null : (store: picked.$1, entries: [picked.$2]);
    }
    final folder = await FilePicker.pickDirectory();
    return folder == null ? null : localChoice([folderPathOf(folder)]);
  }

  Future<DownloadPlace?> downloadPlace(DeviceSettingsStore settings, {bool choose = false}) async {
    final saved = settings.value;
    if (isAndroid) {
      final known = saved.downloadFolder;
      if (!choose && known != null && await DocumentStore.canUse(known)) {
        return (store: DocumentStore.folder(known), folder: '/', label: saved.downloadFolderName ?? '');
      }
      if (!choose && known == null) {
        final downloads = await PhoneDownloads.open();
        if (downloads != null) return (store: downloads, folder: '/', label: PhoneDownloads.label);
      }
      final folder = await chooseDownloadFolder();
      if (folder == null) return null;
      if (!choose) {
        await settings.update(
          settings.value.copyWith(downloadFolder: () => folder.address, downloadFolderName: () => folder.name),
        );
      }
      return (store: DocumentStore.folder(folder.address), folder: '/', label: folder.name);
    }
    if (choose) {
      final folder = await chooseDownloadFolder(from: saved.downloadFolder);
      return folder == null ? null : (store: LocalStore.instance, folder: folder.address, label: folder.name);
    }
    final folder = await localDownloads(saved);
    return (store: LocalStore.instance, folder: folder, label: folder);
  }

  Future<bool> asksForDownloadFolder() async => isAndroid && !await PhoneDownloads.available;

  Future<({String address, String name})?> chooseDownloadFolder({String? from}) async {
    if (isAndroid) {
      final folder = await DocumentStore.chooseDownloadFolder();
      return folder == null ? null : (address: folder.uri, name: folder.name);
    }
    final folder = await FilePicker.pickDirectory(initialDirectory: from);
    if (folder == null) return null;
    final path = folderPathOf(folder);
    return (address: path, name: path);
  }

  static Future<String> localDownloads(DeviceSettings settings) async {
    final chosen = settings.downloadFolder;
    if (chosen != null && await Directory(chosen).exists()) return chosen;
    return (await getDownloadsDirectory() ?? await getApplicationDocumentsDirectory()).path;
  }

  Future<String?> chooseProgram() async {
    final files = await FilePicker.pickFiles(
      type: Platform.isWindows ? FileType.custom : FileType.any,
      allowedExtensions: Platform.isWindows ? const ['exe'] : null,
      initialDirectory: Platform.isWindows ? Platform.environment['ProgramFiles'] : null,
    );
    return files.firstOrNull?.path;
  }

  Future<bool> openLocal(String path, {String? program}) async {
    if (Platform.isWindows && program == null) return openInWindows(path);
    try {
      final (command, arguments) = switch (program) {
        final chosen? => (chosen, [path]),
        null when Platform.isMacOS => ('open', [path]),
        null => ('xdg-open', [path]),
      };
      await Process.start(command, arguments, mode: ProcessStartMode.detached);
      return true;
    } on ProcessException {
      return false;
    }
  }

  Future<bool> showLocal(String path) async {
    if (!Platform.isWindows) return openLocal(LocalStore.instance.parent(path));
    try {
      await Process.start('explorer.exe', ['/select,', path], mode: ProcessStartMode.detached);
      return true;
    } on ProcessException {
      return false;
    }
  }

  Future<bool> openResult(Transfer transfer) => switch (transfer.to) {
    final DocumentStore documents => documents.view(transfer.result!),
    _ => openLocal(transfer.result!),
  };

  Future<bool> shareResult(Transfer transfer) => (transfer.to as DocumentStore).share(transfer.result!);

  Future<Directory> temporary() => getTemporaryDirectory();
}

Future<Chosen> localChoice(List<String> paths) async => (
  store: LocalStore.instance as FileStore,
  entries: [for (final path in paths) ?await LocalStore.instance.info(path)],
);

final _runnable = {
  ...('exe com bat cmd msi msp scr pif cpl lnk url reg hta jar jse js vbs vbe wsf wsh ws ps1 psm1 msc scf inf '
          'gadget application appref-ms sh run desktop command chm hlp iso img vhd vhdx xll search-ms library-ms '
          'website diagcab settingcontent-ms bash zsh ksh csh fish py pyw pyz pyzw pyc pyo rb rbw pl php tcl lua ahk '
          'jnlp msix msixbundle appx appxbundle appinstaller mst ps1xml psd1 cdxml theme themepack deskthemepack rdp '
          'docm dotm xlsm xltm xlam pptm potm ppam ppsm sldm iqy slk wsc sct xbap mde ade accde')
      .split(' '),
};

bool isRunnable(String name) =>
    name.contains('.') && _runnable.contains(name.substring(name.lastIndexOf('.') + 1).toLowerCase());

const _images = {'png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp'};

bool isImage(String name) => _images.contains(extensionOf(name));

final _notText = {
  ...('zip gz tgz bz2 xz zst 7z rar tar pdf doc docx xls xlsx ppt pptx odt ods odp mp3 wav flac ogg m4a mp4 mkv '
          'avi mov webm exe dll so o a bin iso img dmg deb rpm apk msi class jar pyc wasm db sqlite sqlite3 woff '
          'woff2 ttf otf eot ico tif tiff heic avif psd ai')
      .split(' '),
};

bool isSurelyNotText(String name) => _notText.contains(extensionOf(name));
