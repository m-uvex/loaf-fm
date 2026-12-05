import QtQuick

QtObject {
    id: root

    function number(n) {
        return Number(n).toLocaleString(Qt.locale(), "f", 0);
    }

    function resolve(key, a) {
        switch (key) {
        case "info.no-preview":
            return qsTr("No preview available");
        case "info.missing":
            return qsTr("This item no longer exists");
        case "info.folder-items":
            return qsTr("Folder · %n item(s)", "", Number(a[0]) || 0);
        case "info.archive-files":
            return qsTr("Archive · %1 files").arg(number(Number(a[0]) || 0));
        case "info.encrypted-archive":
            return qsTr("Encrypted archive");
        case "info.press-enter":
            return qsTr("Press Enter to open it");
        case "info.binary-file":
            return qsTr("Binary file · no text preview");
        case "drive.root":
            return qsTr("Root (/)");
        case "drive.volume":
            return qsTr("%1 Volume");
        case "name.empty":
            return qsTr("The name can't be empty");
        case "name.reserved":
            return qsTr("\".\" and \"..\" are reserved names");
        case "name.slash":
            return qsTr("Names can't contain \"/\"");
        case "name.invalid":
            return qsTr("Invalid character in name");
        case "name.too-long":
            return qsTr("The name is too long");
        case "place.home":
            return qsTr("Home");
        case "place.pc":
            return qsTr("This PC");
        case "place.recent":
            return qsTr("Recent");
        case "place.starred":
            return qsTr("Starred");
        case "place.trash":
            return qsTr("Trash");
        case "notify.cancelled":
            return qsTr("Cancelled");
        case "notify.bookmark-added":
            return qsTr("Added “%1” to the sidebar");
        case "notify.folder-missing":
            return qsTr("That folder doesn't exist");
        case "notify.smb-missing":
            return qsTr("That SMB share no longer exists");
        case "notify.keyring-error":
            return qsTr("Could not save the password in the system keyring");
        case "notify.no-app-for-file":
            return qsTr("No application can open “%1”");
        case "notify.app-missing":
            return qsTr("That application is no longer installed");
        case "notify.app-start-error":
            return qsTr("Could not start %1: %2");
        case "notify.app-default-set":
            return qsTr("%1 now opens %2 files");
        case "notify.cmd-error":
            return qsTr("Could not run the command: %1");
        case "notify.script-error":
            return qsTr("Could not run the script: %1");
        case "notify.pkexec-missing":
            return qsTr("pkexec (polkit) is not installed");
        case "notify.mtp-no-trash":
            return qsTr("Phone files have no trash. Use Delete Permanently.");
        case "notify.already-exists":
            return qsTr("“%1” already exists");
        case "notify.create-error":
            return qsTr("Could not create “%1”: %2");
        case "notify.renamed":
            return qsTr("%n item(s) renamed", "", Number(a[0]) || 0);
        case "notify.cloudflared-installed":
            return qsTr("Cloudflare Tunnel agent installed successfully");
        case "notify.cloudflared-install-failed":
            return qsTr("Failed to install cloudflared: %1");
        case "op.smb-disconnecting":
            return qsTr("Disconnecting from %1");
        case "op.smb-connecting":
            return qsTr("Connecting to %1");
        case "op.mtp-downloading":
            return qsTr("Downloading phone file");
        case "op.opening-member":
            return qsTr("Opening %1");
        case "op.mtp-previewing":
            return qsTr("Downloading phone preview");
        case "op.mtp-transferring":
            return qsTr("Transferring phone files");
        case "op.moving":
            return qsTr("Moving %n item(s) to %1", "", Number(a[0]) || 0).arg(a[1] || "");
        case "op.copying":
            return qsTr("Copying %n item(s) to %1", "", Number(a[0]) || 0).arg(a[1] || "");
        case "op.linking":
            return qsTr("Linking %n item(s) to %1", "", Number(a[0]) || 0).arg(a[1] || "");
        case "op.trashing":
            return qsTr("Moving %n item(s) to the trash", "", Number(a[0]) || 0);
        case "op.deleting-phone":
            return qsTr("Deleting phone files");
        case "op.deleting":
            return qsTr("Deleting %n item(s)", "", Number(a[0]) || 0);
        case "op.restoring":
            return qsTr("Restoring %n item(s)", "", Number(a[0]) || 0);
        case "op.emptying-trash":
            return qsTr("Emptying the trash");
        case "op.compressing":
            return qsTr("Compressing into “%1”");
        case "op.extracting":
            return qsTr("Extracting “%1”");
        case "op.mtp-creating":
            return qsTr("Creating %1 on phone");
        case "op.mtp-renaming":
            return qsTr("Renaming phone item");
        case "outcome.smb-connected":
            return qsTr("Connected to %1");
        case "outcome.mtp-opened":
            return qsTr("Opened a downloaded copy. Copy changes back to update the phone.");
        case "outcome.mtp-transfer-complete":
            return qsTr("Phone transfer complete");
        case "outcome.trashed":
            return qsTr("%n item(s) moved to the trash", "", Number(a[0]) || 0);
        case "outcome.mtp-deleted":
            return qsTr("Phone files deleted");
        case "outcome.deleted":
            return qsTr("Deleted %n item(s)", "", Number(a[0]) || 0);
        case "outcome.delete-err":
            return qsTr("Could not delete %1 items: %2");
        case "outcome.restored":
            return qsTr("%n item(s) restored", "", Number(a[0]) || 0);
        case "outcome.trash-emptied":
            return qsTr("Trash emptied");
        case "outcome.trash-partial-err":
            return qsTr("Some items could not be deleted: %1");
        case "outcome.created-archive":
            return qsTr("Created “%1”");
        case "outcome.archive-create-err":
            return qsTr("Could not create the archive: %1");
        case "outcome.extracted":
            return qsTr("Extracted “%1”");
        case "outcome.extracted-partly":
            return qsTr("Extracted “%1” only partly: %2");
        case "outcome.extract-err":
            return qsTr("Could not extract “%1”: %2");
        case "outcome.mtp-created":
            return qsTr("Created on phone");
        case "outcome.mtp-renamed":
            return qsTr("Renamed on phone");
        case "outcome.moved":
            return qsTr("%n item(s) moved", "", Number(a[0]) || 0);
        case "outcome.copied":
            return qsTr("%n item(s) copied", "", Number(a[0]) || 0);
        case "outcome.linked":
            return qsTr("%n item(s) linked", "", Number(a[0]) || 0);
        case "outcome.transfer-failed":
            return qsTr("%1 %2 items; %3 failed: %4");
        case "pane.error-permission":
            return qsTr("You don't have permission to view this folder");
        case "pane.error-notfound":
            return qsTr("This folder no longer exists");
        case "archive.error-password":
            return qsTr("This archive needs a password");
        case "archive.error-missing-tool":
            return qsTr("'%1' is not installed");
        case "archive.error-cancelled":
            return qsTr("Cancelled");
        case "archive.error-empty":
            return qsTr("Nothing to compress");
        case "archive.error-not-archive":
            return qsTr("Not an archive");
        case "archive.error-not-found":
            return qsTr("The file was not found in the archive");
        case "share.error-tool-missing":
            return qsTr("Neither curl, wget, nor python3 was found to download cloudflared");
        case "share.error-download-failed":
            return qsTr("Download failed");
        case "share.error-no-files":
            return qsTr("No files selected");
        case "share.error-cloudflared-missing":
            return qsTr("cloudflared is not installed");
        case "share.error-no-url":
            return qsTr("Tunnel did not produce a public URL");
        case "share.error-no-network":
            return qsTr("No network connection to share on");
        case "share.error-timeout":
            return qsTr("Timed out waiting for Cloudflare Tunnel to connect");
        case "trash.error-no-usable":
            return qsTr("This drive has no usable trash folder");
        case "trash.error-already":
            return qsTr("Item is already in the trash");
        case "trash.error-unsafe":
            return qsTr("Unsafe trash directory");
        case "list.join":
            return a.join("; ");
        case "outcome.restore-failed":
            return qsTr("Restored %1 items. Failed: %2");
        case "outcome.restore-no-record":
            return qsTr("%1: no trash record");
        case "outcome.restore-item-failed":
            return qsTr("%1: %2");
        case "outcome.item-failed":
            return qsTr("%1: %2");
        case "outcome.archive-create-failed":
            return qsTr("Could not create the archive: %1");
        case "outcome.rename-duplicate":
            return qsTr("Two items would be named “%1”");
        case "outcome.rename-exists":
            return qsTr("“%1” already exists");
        case "outcome.rename-no-parent":
            return qsTr("Can't rename this item");
        case "outcome.rename-invalid-list":
            return qsTr("Invalid rename list");
        case "outcome.exists-again":
            return qsTr("“%1” exists again at its old place");
        case "notify.undoing":
            return qsTr("Undoing %1");
        case "notify.redoing":
            return qsTr("Redoing %1");
        case "notify.undone":
            return qsTr("Undid %1");
        case "notify.redone":
            return qsTr("Redid %1");
        case "notify.undo-failed":
            return qsTr("Could not undo %1: %2");
        case "notify.redo-failed":
            return qsTr("Could not redo %1: %2");
        case "op.mounting":
            return qsTr("Mounting %1");
        case "op.unmounting":
            return qsTr("Unmounting %1");
        case "op.ejecting":
            return qsTr("Ejecting %1");
        case "op.unlocking":
            return qsTr("Unlocking %1");
        case "op.locking":
            return qsTr("Locking %1");
        case "op.renaming-drive":
            return qsTr("Renaming %1");
        case "outcome.restored-renamed":
            return qsTr("Restored %1 items (%2 renamed because the name was taken)");
        case "outcome.restore-failed-renamed":
            return qsTr("Restored %1 items (%2 renamed because the name was taken). Failed: %3");
        case "outcome.transferred-skipped":
            return qsTr("%1 %2 items, %3 skipped");
        case "outcome.skipped-only":
            return qsTr("%1 skipped");
        case "outcome.inside-itself":
            return qsTr("Can't put “%1” inside itself");
        case "network.error-gio-missing":
            return qsTr("GVfs (gio) is not installed");
        case "network.error-mount-failed":
            return qsTr("The share could not be mounted");
        case "network.error-folder-not-found":
            return qsTr("%1 mounted, but its local folder was not found");
        case "drive.error-block-only":
            return qsTr("This action is only supported for block devices");
        case "drive.error-udisks-missing":
            return qsTr("udisks2 (udisksctl) is not installed");
        case "drive.error-udisks-failed":
            return qsTr("UDisks reported an error");
        case "drive.error-no-mountpoint":
            return qsTr("Mounted device has no discoverable mount point");
        case "drive.error-rename-block-only":
            return qsTr("Renaming is only supported for block devices");
        case "drive.error-gdbus-missing":
            return qsTr("gdbus (glib2) is not installed");
        case "drive.error-rename-failed":
            return qsTr("Could not rename the drive");
        case "drive.mtp-device":
            return qsTr("MTP Device");
        case "outcome.drive-ejected":
            return qsTr("It is now safe to remove the drive");
        case "outcome.redo-not-in-trash":
            return qsTr("The items are no longer in the trash");
        case "outcome.verb-moved":
            return qsTr("Moved");
        case "outcome.verb-linked":
            return qsTr("Linked");
        case "outcome.verb-copied":
            return qsTr("Copied");
        case "op.detail-progress":
            return qsTr("%1 of %2");
        case "op.writing-drive":
            return qsTr("Writing to the drive…");
        case "share.error-install-in-progress":
            return qsTr("Installation already in progress");
        case "share.error-create-bin-dir":
            return qsTr("Failed to create bin directory: %1");
        case "share.error-unsupported-arch":
            return qsTr("Unsupported architecture: %1");
        case "share.error-move-binary":
            return qsTr("Failed to move binary: %1");
        case "share.error-compression-failed":
            return qsTr("Compression failed: %1");
        case "share.error-bind-port":
            return qsTr("Failed to bind local port: %1");
        case "share.error-spawn-cloudflared":
            return qsTr("Failed to spawn cloudflared: %1");
        case "share.error-capture-stderr":
            return qsTr("Failed to capture cloudflared output");
        case "archive.error-tool-failed":
            return qsTr("The archive tool reported an error");
        case "archive.error-unsupported-format":
            return qsTr("Unsupported archive format “%1”");
        case "notify.no-terminal":
            return qsTr("No terminal emulator found");
        case "notify.empty-exec":
            return qsTr("Application has an empty Exec line");
        case "fsops.error-copy-into-self":
            return qsTr("Cannot copy a folder into itself");
        case "fsops.error-move-into-self":
            return qsTr("Cannot move a folder into itself");
        case "fsops.error-dest-exists":
            return qsTr("Destination already exists");
        case "fsops.error-overlap":
            return qsTr("Source and destination overlap");
        case "fsops.error-same-item":
            return qsTr("Source and destination are the same item");
        case "trash.error-no-filename":
            return qsTr("Invalid file name");
        case "trash.error-no-mountpoint":
            return qsTr("Could not determine mount point");
        case "undo.trash":
            return qsTr("Move to Trash");
        case "undo.compress":
            return qsTr("Compress");
        case "undo.extract":
            return qsTr("Extract");
        case "undo.new-folder":
            return qsTr("New Folder");
        case "undo.new-file":
            return qsTr("New File");
        case "undo.new-document":
            return qsTr("New Document");
        case "undo.rename":
            return qsTr("Rename");
        case "undo.move":
            return qsTr("Move");
        case "undo.link":
            return qsTr("Link");
        case "undo.copy":
            return qsTr("Copy");
        case "mtp.error-parse-response":
            return qsTr("Failed to parse phone response: %1");
        case "mtp.error-missing-entries":
            return qsTr("Missing entries in phone response");
        case "mtp.error-invalid-filename":
            return qsTr("Phone returned an invalid or duplicate filename");
        case "mtp.error-invalid-url":
            return qsTr("Invalid phone URL");
        case "mtp.error-root-mkdir":
            return qsTr("Cannot create a folder in the device root");
        case "mtp.error-invalid-dir-name":
            return qsTr("Invalid folder name");
        case "mtp.error-mkdir-failed":
            return qsTr("Failed to create folder on phone");
        case "mtp.error-root-rename":
            return qsTr("Cannot rename device or storage root");
        case "mtp.error-no-parent":
            return qsTr("Target has no parent folder");
        case "mtp.error-invalid-rename":
            return qsTr("Invalid new name");
        case "mtp.error-already-exists":
            return qsTr("An item with that name already exists on the phone");
        case "mtp.error-rename-failed":
            return qsTr("Failed to rename item on phone");
        case "mtp.error-root-delete":
            return qsTr("Cannot delete device or storage root");
        case "mtp.error-delete-failed":
            return qsTr("Failed to delete %1");
        case "mtp.error-root-download":
            return qsTr("Cannot download device or storage root as a file");
        case "mtp.error-file-not-found":
            return qsTr("File not found on phone");
        case "mtp.error-dir-single-download":
            return qsTr("Cannot download a folder as a single file");
        case "mtp.error-invalid-utf8":
            return qsTr("Invalid UTF-8 in file path");
        case "mtp.error-download-failed":
            return qsTr("Failed to download file from phone");
        case "mtp.error-download-size":
            return qsTr("Downloaded phone file has an unexpected size");
        case "mtp.error-source-disappeared":
            return qsTr("Source disappeared during move");
        case "mtp.error-cancelled-preserved":
            return qsTr("Cancelled; source preserved");
        case "mtp.error-unsupported-type":
            return qsTr("Unsupported file type for phone transfer: %1");
        case "mtp.error-source-changed":
            return qsTr("Source changed during transfer; it has been preserved");
        case "mtp.error-not-mtp-path":
            return qsTr("Neither source nor destination is a phone path");
        case "mtp.error-no-links":
            return qsTr("Phone storage supports copy and move, not links");
        case "mtp.error-root-transfer":
            return qsTr("Cannot transfer directly to or from the device root");
        case "mtp.error-stat-source":
            return qsTr("Failed to inspect %1: %2");
        case "mtp.error-cleanup-source":
            return qsTr("Failed to clean up %1: %2");
        case "mtp.error-dest-not-dir":
            return qsTr("Local destination must be an existing folder");
        case "mtp.error-copy-into-self":
            return qsTr("Cannot copy a folder into itself");
        case "mtp.error-upload-failed":
            return qsTr("Failed to upload file to %1");
        case "mtp.error-upload-verify":
            return qsTr("Phone upload size could not be verified; source preserved");
        case "mtp.error-read-dir":
            return qsTr("Failed to read folder %1: %2");
        case "mtp.error-download-incomplete":
            return qsTr("Phone download was incomplete; source preserved");
        case "mtp.error-create-local-dir":
            return qsTr("Failed to create local folder %1: %2");
        default:
            return undefined;
        }
    }
}
