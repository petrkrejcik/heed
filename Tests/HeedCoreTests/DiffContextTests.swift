@testable import HeedCore
import Testing

struct DiffContextTests {
    private func file(_ path: String, status: FileDiff.Status = .modified) -> FileDiff {
        FileDiff(path: path, status: status, hunks: [], binary: false, staged: false)
    }

    @Test func classifiesLayersPluginsAndRoles() {
        let files = [
            file("x-pack/platform/plugins/shared/agent_builder/public/components/conversation_input.tsx"),
            file("x-pack/platform/plugins/shared/agent_builder/public/hooks/use_attachment_uploads.ts"),
            file("x-pack/platform/plugins/shared/agent_builder_platform/server/routes/attachments.ts"),
            file("x-pack/platform/packages/shared/agent-builder/agent-builder-common/telemetry/document_events.ts"),
            file("x-pack/platform/plugins/shared/agent_builder/public/attachments/index.ts"),
            file("x-pack/platform/plugins/shared/agent_builder/README.md"),
        ]
        let texts: [String: String] = [
            files[0].path: "export const ConversationInput = () => <div />;",
            files[1].path: "export function useAttachmentUploads() { return []; }",
            files[2].path: "export const registerAttachmentRoutes = () => {};",
            files[3].path: "export function reportDocumentRead() {}",
            files[4].path: "export { upload } from './upload';\nexport { types } from './types';",
        ]
        let ctx = DiffContext.analyze(files: files, texts: texts)

        let comp = ctx[files[0].path]!
        #expect(comp.layer == .client)
        #expect(comp.plugin == "agent_builder")
        #expect(comp.role == .component)
        #expect(comp.displayName == "ConversationInput")

        let hook = ctx[files[1].path]!
        #expect(hook.layer == .client)
        #expect(hook.role == .hook)
        #expect(hook.displayName == "useAttachmentUploads")

        let route = ctx[files[2].path]!
        #expect(route.layer == .server)
        #expect(route.plugin == "agent_builder_platform")
        #expect(route.role == .route)
        #expect(route.displayName == "registerAttachmentRoutes")

        let telemetry = ctx[files[3].path]!
        #expect(telemetry.layer == .common)
        #expect(telemetry.plugin == "agent-builder-common")
        #expect(telemetry.role == .telemetry)
        #expect(telemetry.displayName == "reportDocumentRead")

        let barrel = ctx[files[4].path]!
        #expect(barrel.role == .barrel)
        #expect(barrel.triage == .reexportsOnly)
        #expect(barrel.displayName == "attachments (index)")

        let docs = ctx[files[5].path]!
        #expect(docs.layer == .docs)
        #expect(docs.displayName == "README.md")
    }

    @Test func buildsInDiffImportGraphAndSiblingTests() {
        let common = file("x-pack/platform/packages/shared/agent-builder/agent-builder-common/telemetry/events.ts")
        let util = file("x-pack/platform/plugins/shared/agent_builder/public/upload_image.ts")
        let test = file("x-pack/platform/plugins/shared/agent_builder/public/upload_image.test.ts", status: .added)
        let comp = file("x-pack/platform/plugins/shared/agent_builder/public/components/chat_input.tsx")

        let texts: [String: String] = [
            common.path: "export function reportUpload() {}",
            util.path: """
            import { reportUpload } from '@kbn/agent-builder-common/telemetry/events';
            export const MAX_SIZE = 1024;
            export const uploadImage = () => reportUpload();
            """,
            test.path: "import { uploadImage } from './upload_image';",
            comp.path: """
            import { uploadImage } from '../upload_image';
            export const ChatInput = () => uploadImage();
            """,
        ]

        let ctx = DiffContext.analyze(files: [common, util, test, comp], texts: texts)

        // Prefers stem-matching export over ALL_CAPS constant.
        #expect(ctx[util.path]?.displayName == "uploadImage")
        // Relative + @kbn/* imports resolved strictly inside the diff.
        #expect(ctx[util.path]?.uses == [common.path])
        #expect(Set(ctx[util.path]?.usedBy ?? []) == Set([test.path, comp.path]))
        #expect(ctx[common.path]?.usedBy == [util.path])
        #expect(ctx[comp.path]?.uses == [util.path])
        // Bidirectional sibling test link.
        #expect(ctx[util.path]?.siblingTestPath == test.path)
        #expect(ctx[test.path]?.siblingSourcePath == util.path)
        #expect(ctx[test.path]?.triage == .newFile)
    }

    @Test func extractsChangedTopLevelSymbolsWithLineNumbers() {
        let old = """
        export const untouched = () => 1;

        export const uploadImage = () => {
          return fetch('/a');
        };

        export class UploadError extends Error {}
        """
        let new = """
        export const untouched = () => 1;

        export const uploadImage = () => {
          const headers = { 'kbn-xsrf': 'true' };
          return fetch('/a', { headers });
        };

        export class UploadError extends Error {
          constructor(public readonly status: number) { super(); }
        }
        """

        let symbols = DiffContext.changedSymbols(old: old, new: new)
        #expect(symbols == [
            DiffChangedSymbol(name: "uploadImage", line: 3),
            DiffChangedSymbol(name: "UploadError", line: 8),
        ])
    }

    @Test func groupsFilesInNaturalReadingOrderAndMovesAlongGroupedOrder() {
        var review = DiffReview()
        let clientFile = file("x-pack/platform/plugins/shared/onechat/public/upload_image.ts")
        let serverFile = file("x-pack/platform/plugins/shared/onechat/server/routes/attachments.ts")
        let commonFile = file("x-pack/platform/plugins/shared/onechat/common/types.ts")
        review.apply(DiffSnapshot(
            scope: .uncommitted, files: [clientFile, serverFile, commonFile], commits: [], mergeBase: "HEAD"
        ))

        let groups = review.visibleGroups(reviewed: ReviewedFiles(), hideTests: false)
        #expect(groups.map(\.layer) == [.common, .server, .client])

        review.select(commonFile.path)
        let moved1 = review.moveVisibleFile(by: 1, reviewed: ReviewedFiles(), hideTests: false, grouped: true)
        #expect(moved1)
        #expect(review.selected == serverFile.path)
        let moved2 = review.moveVisibleFile(by: 1, reviewed: ReviewedFiles(), hideTests: false, grouped: true)
        #expect(moved2)
        #expect(review.selected == clientFile.path)
    }
}
