import { UserScriptManualSourceEditOwner } from '../../../core/userscripts/UserScriptInstallSessionCoordinator';
import { CENTERED_DIALOG_SYSTEM_TALL_SURFACE_MODIFIER } from '../common/CenteredDialogSurface';
import { UserScriptEditorController, UserScriptSourceEditScreen } from './UserScriptSourceEditScreen';

@CustomDialog
export struct UserScriptSourceEditDialog {
  controller?: CustomDialogController;
  editor: UserScriptEditorController = new UserScriptEditorController();
  owner: UserScriptManualSourceEditOwner = {
    windowId: '', surface: 'native_tab', dataScope: '', privacyMode: '', boundarySource: '', hostSessionId: ''
  };
  scriptId: string = '';
  editToken: string = '';
  canEdit: () => boolean = () => true;
  onClose: (saved: boolean) => void = (_saved: boolean) => {};

  build() {
    Column() {
      UserScriptSourceEditScreen({
        editor: this.editor,
        owner: this.owner,
        scriptId: this.scriptId,
        editToken: this.editToken,
        canEdit: this.canEdit,
        onClose: this.onClose
      })
    }
    .attributeModifier(CENTERED_DIALOG_SYSTEM_TALL_SURFACE_MODIFIER)
    .keyboardShortcut(FunctionKey.ESC, [], () => this.editor.back?.())
  }
}
