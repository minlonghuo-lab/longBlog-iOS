from pathlib import Path
import unittest
ROOT=Path(__file__).resolve().parents[1]
def src(n):return (ROOT/'src'/n).read_text()
class MemosIntegration(unittest.TestCase):
 def test_connection_uses_verified_gateway_and_shared_sign_in(self):
  client=src('LBMemosClient.m')
  endpoint=client.split('static NSURL *LBTransportEndpointURL')[1].split('static NSString *LBSafeName')[0]
  self.assertIn('if (![prefix isEqual:@"/v1/memos"]) return nil;',endpoint)
  self.assertIn('return LBAuthSession.shared.memosTransportBase;',client)
  self.assertNotIn('configureBaseURL:',client)
  views=src('LBMemosViews.m')
  self.assertIn('LBPresentSettings(from)',views)
  self.assertNotIn('@interface LBMemosConnection',views)
 def test_401_cannot_trigger_reverification_loop(self):
  s=src('LBMemosClient.m')
  recovery=s.split('- (void)handleRejectedBearer:')[1].split('- (void)cacheIndexResources')[0]
  self.assertIn('invalidateAccessTokenIfCurrent:bearer',recovery)
  self.assertNotIn('[self reset]',recovery)
  self.assertNotIn('[self validate:',recovery)
  timeline=src('LBMemosTimeline.m');self.assertIn('if (client.authenticationRequired)',timeline)
  reset=timeline.split('if (_context != LBMemosClient.shared.generation) {')[1].split('NSDictionary *memo')[0]
  self.assertNotIn('[self refresh]',reset)
  self.assertIn('[_table reloadData]',reset)
 def test_identity_precedes_editor_and_draft_restore(self):
  compose=src('LBMemosTimeline.m').split('- (void)compose {')[1].split('- (void)pickTag')[0]
  self.assertLess(compose.index('if (!LBMemosClient.shared.user)'),compose.index('LBMemosEditor *editor'))
  self.assertIn('originalSnapshot',src('LBMemosClient.m'))
  self.assertIn('_original = [snapshot copy]',src('LBMemosEditor.m'))
 def test_private_preview_clears_on_account_change(self):
  self.assertIn('@"memosGeneration"',src('LBMemosViews.m'))
  reader=src('LBPostReader.m');self.assertIn('- (void)memosConnectionChanged:',reader)
  self.assertIn('if (![self memosPreviewCurrent]) return;',reader)
  self.assertIn('[_web removeFromSuperview]; _web = nil',reader)
 def test_full_photos_and_preview_frameworks(self):
  yaml=(ROOT/'project.yaml').read_text()
  for name in ['PhotosUI','UniformTypeIdentifiers','QuickLook']:self.assertIn(name,yaml)
 def test_search_pagination_scope_and_no_public_fallback(self):
  t=src('LBMemosTimeline.m');self.assertIn('搜索说说',t)
  self.assertIn('allState:self->_state text:@"" tag:@""',t)
  self.assertNotIn('LBSiteData.shared.memos',t)
if __name__=='__main__':unittest.main(verbosity=2)
