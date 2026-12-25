"""Keep the remote distribution's external target edges aligned with their leaf owners."""
import copy
import json
from pathlib import Path
import subprocess
import unittest


ROOT = Path(__file__).resolve().parents[1]


def dump(path):
    result = subprocess.run(['swift', 'package', '--package-path', str(path), 'dump-package'],
                            check=True, capture_output=True, text=True)
    return json.loads(result.stdout)


def external_edges(manifest, target):
    remote = {entry['sourceControl'][0]['identity'].lower(): entry['sourceControl'][0]
              for entry in manifest['dependencies'] if 'sourceControl' in entry}
    node = next(node for node in manifest['targets'] if node['name'] == target)
    return [(edge['product'], remote[edge['product'][1].lower()])
            for edge in node['dependencies']
            if 'product' in edge and edge['product'][1].lower() in remote]


def distribution_errors(root, leaf, target):
    errors = []
    actual = external_edges(root, target)
    for product, declaration in external_edges(leaf, target):
        match = next((package for edge, package in actual if edge == product), None)
        if match is None:
            errors.append(f'{target} is missing external product {product[:2]}')
        elif any(match[key] != declaration[key] for key in ['location', 'requirement']):
            errors.append(f'{target} changes the leaf URL/version for {product[:2]}')
    return errors


def binary_identity_errors(root, leaf):
    root_binary = [target for target in root['targets'] if target['type'] == 'binary' and target['name'] == 'LeapSDK']
    leaf_binary = [target for target in leaf['targets'] if target['type'] == 'binary' and target['name'] == 'LeapSDK']
    if len(root_binary) != 1 or len(leaf_binary) != 1:
        return ['LeapSDK requires one declaration per distribution graph']
    return [f'LeapSDK {key} differs from the canonical leaf' for key in ['url', 'checksum']
            if root_binary[0].get(key) != leaf_binary[0].get(key)]

def dependency_names(target):
    return {next(iter(edge.values()))[0] for edge in target['dependencies']}


def concrete_product_errors(manifest):
    targets = {target['name'] for target in manifest['targets']}
    return [product['name'] for product in manifest['products']
            if product['targets'] != [product['name']] or product['name'] not in targets]


def leap_native_errors(root, owner):
    expected = {target['name']: target for target in owner['targets'] if target['type'] == 'binary'}
    actual = {target['name']: target for target in root['targets'] if target['type'] == 'binary'}
    provider = next(target for target in root['targets'] if target['name'] == 'LEAPProvider')
    errors = []
    for name, binary in expected.items():
        if name not in actual or any(actual[name].get(key) != binary.get(key) for key in ['url', 'checksum']):
            errors.append(f'LEAP changes or omits native artifact {name}')
        if name not in dependency_names(provider):
            errors.append(f'LEAP omits native linkage {name}')
    return errors


class DistributionManifestTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.root = dump(ROOT)
        cls.binary_leaf = dump(ROOT / 'Providers/LEAP/Packages/NativeAILeapSDK')
        cls.leap_owner = dump(ROOT / "Providers/LEAP/Packages/NativeAILeapSDK")
        cls.remote_text = dump(ROOT / 'Providers/RemoteText')
        cls.leaves = {
            'MarkdownSyntax': dump(ROOT / 'Knowledge/ASK/Packages/DocumentCore'),
            'LEAPProvider': dump(ROOT / 'Providers/LEAP'),
            'MLXProvider': dump(ROOT / 'Providers/MLX'),
            'MLXModelRegistry': dump(ROOT / 'Providers/MLX'),
        }
        cls.providers = {
            'MLXProvider': dump(ROOT / 'Providers/MLX'),
            'MLXModelRegistry': dump(ROOT / 'Providers/MLX'),
            'ChatGPTTextProvider': dump(ROOT / 'Providers/ChatGPT/TextProvider'),
            'AppleSystemModelProvider': dump(ROOT / 'Providers/AppleSystemModel'),
            'ChatGPTImageCapability': dump(ROOT / 'Agent/RunoPackage/Packages/ChatGPTImageCapability'),
            'LinoProvider': dump(ROOT / 'Providers/Lino'),
            'RunoLinoTransport': dump(ROOT / 'Providers/Lino'),
            'RemoteTextSupport': cls.remote_text,
            'ClaudeMessagesProvider': cls.remote_text,
            'GoogleInteractionsProvider': cls.remote_text,
        }

    def test_remote_text_products_are_independent_optional_leaves(self):
        providers = {'GoogleInteractionsProvider', 'ClaudeMessagesProvider'}
        modules = providers | {'RemoteTextSupport'}
        for manifest in (self.root, self.remote_text):
            graph = {t['name']: dependency_names(t) for t in manifest['targets'] if t['type'] != 'test'}
            products = {p['name']: p['targets'] for p in manifest['products']}
            self.assertNotIn('RemoteTextSupport', products)
            self.assertEqual(graph['RemoteTextSupport'], {'LanguageModelCore'})
            for name in providers:
                self.assertEqual(products[name], [name])
                self.assertEqual(graph[name], {'LanguageModelCore', 'RemoteTextSupport'})
            for name in graph.keys() - modules:
                self.assertFalse(graph[name] & modules, name)
        self.assertEqual(concrete_product_errors(self.remote_text), [])
        self.assertEqual({p['name'] for p in self.remote_text['products']}, providers)
        for name in modules:
            node = next(t for t in self.root['targets'] if t['name'] == name)
            self.assertEqual(node['path'], 'Providers/RemoteText/Sources/' + name)

    def test_binary_distribution_preserves_leaf_url_and_checksum(self):
        self.assertEqual(binary_identity_errors(self.root, self.binary_leaf), [])

    def test_changed_binary_url_checksum_or_duplicate_is_rejected(self):
        for key in ['url', 'checksum']:
            mutant = copy.deepcopy(self.root)
            binary = next(target for target in mutant['targets'] if target['name'] == 'LeapSDK')
            binary[key] += '-changed'
            self.assertTrue(binary_identity_errors(mutant, self.binary_leaf))
        mutant = copy.deepcopy(self.root)
        binary = next(target for target in mutant['targets'] if target['name'] == 'LeapSDK')
        mutant['targets'].append(copy.deepcopy(binary))
        self.assertTrue(binary_identity_errors(mutant, self.binary_leaf))

    def test_external_edges_preserve_leaf_product_url_and_version(self):
        for target, leaf in self.leaves.items():
            with self.subTest(target=target):
                self.assertTrue(external_edges(leaf, target))
                self.assertEqual(distribution_errors(self.root, leaf, target), [])

    def test_each_missing_edge_is_detected(self):
        for target, leaf in self.leaves.items():
            for product, _ in external_edges(leaf, target):
                with self.subTest(target=target, product=product[0]):
                    mutant = copy.deepcopy(self.root)
                    node = next(node for node in mutant['targets'] if node['name'] == target)
                    node['dependencies'] = [edge for edge in node['dependencies']
                                            if edge.get('product') != product]
                    self.assertTrue(distribution_errors(mutant, leaf, target))

    def test_folio_reading_agent_uses_one_source_and_only_the_read_path(self):
        leaf = dump(ROOT / 'Knowledge/FolioReadingAgent')
        for manifest in (self.root, leaf):
            self.assertIn('FolioReadingAgent', [p['name'] for p in manifest['products']])
            target = next(t for t in manifest['targets'] if t['name'] == 'FolioReadingAgent')
            self.assertEqual(set(dependency_names(target)), {
                'ChatGPTAccount', 'ChatGPTTextProvider',
                'AppleSystemModelProvider', 'LanguageModelCore', 'LanguageModelRuntime'})
        root_target = next(t for t in self.root['targets'] if t['name'] == 'FolioReadingAgent')
        self.assertEqual(root_target['path'], 'Knowledge/FolioReadingAgent/Sources/FolioReadingAgent')
        for module in ('Runo', 'RunoDomain', 'LanguageModelCore', 'LanguageModelRuntime', 'ChatGPTTextProvider'):
            dependencies = dependency_names(next(t for t in self.root['targets'] if t['name'] == module))
            self.assertFalse(any(d.startswith(('Folio', 'ASK')) for d in dependencies))

    def test_optional_agent_tools_match_leaf_products(self):
        leaf = dump(ROOT / "Agent/RunoPackage")
        for name in ("RunoSkills", "RunoSkillsWeb", "RunoTools", "RunoBrowser", "RunoHTML", "RunoWeb"):
            with self.subTest(name=name):
                for manifest in (self.root, leaf):
                    self.assertIn(name, [p["name"] for p in manifest["products"] if p["targets"] == [name]])
                root_target, leaf_target = (next(t for t in m["targets"] if t["name"] == name)
                                            for m in (self.root, leaf))
                self.assertEqual(dependency_names(root_target), dependency_names(leaf_target))
                self.assertEqual(root_target["path"], f"Agent/RunoPackage/Sources/{name}")

    def test_products_select_concrete_modules_without_composition_targets(self):
        self.assertEqual(concrete_product_errors(self.root), [])
        products = {product['name'] for product in self.root['products']}
        for required in ['Runo', 'RunoDomain', 'LanguageModelCore', 'ModelHub', 'RunoChatUI', 'RunoUIIntegration',
                         'LanguageModelRuntime', 'ChatGPTAccount', 'ChatGPTTextProvider',
                         'ChatGPTImage', 'ChatGPTImageCapability', 'AppleSystemModelProvider',
                         'MLXProvider', 'MLXModelRegistry', 'LEAPProvider', 'LinoProvider']:
            self.assertIn(required, products)
        self.assertNotIn('RunoLinoTransport', products)
        mutant = copy.deepcopy(self.root)
        mutant['products'][0]['targets'].append('ChatGPTAccount')
        self.assertTrue(concrete_product_errors(mutant))

    def test_provider_edges_settings_and_resources_match_leaf_owners(self):
        for name, leaf in self.providers.items():
            with self.subTest(target=name):
                actual = next(target for target in self.root['targets'] if target['name'] == name)
                expected = next(target for target in leaf['targets'] if target['name'] == name)
                self.assertEqual(dependency_names(actual), dependency_names(expected))
                self.assertEqual(actual.get('settings', []), expected.get('settings', []))
                self.assertEqual(actual.get('resources', []), expected.get('resources', []))
                self.assertTrue((ROOT / actual['path']).is_dir())

    def test_leap_native_artifacts_and_linkage_match_owner(self):
        self.assertEqual(leap_native_errors(self.root, self.leap_owner), [])
        mutant = copy.deepcopy(self.root)
        node = next(target for target in mutant['targets'] if target['name'] == 'LEAPProvider')
        node['dependencies'] = [edge for edge in node['dependencies']
                                if next(iter(edge.values()))[0] != 'inference_engine']
        self.assertTrue(leap_native_errors(mutant, self.leap_owner))
        mutant = copy.deepcopy(self.root)
        next(target for target in mutant['targets'] if target['name'] == 'inference_engine')['checksum'] = '0' * 64
        self.assertTrue(leap_native_errors(mutant, self.leap_owner))

    def test_declared_product_deployment_floors_match_supported_baseline(self):
        root_platforms = {entry['platformName']: entry['version'] for entry in self.root['platforms']}
        self.assertEqual(root_platforms, {'ios': '17.0', 'macos': '26.0'})
        for manifest in [self.leaves['MLXProvider'], dump(ROOT / 'UI/Chat'), dump(ROOT / 'UI/Integration')]:
            self.assertEqual({p['platformName']: p['version'] for p in manifest['platforms']}, root_platforms)
        lino_platforms = {entry['platformName']: entry['version'] for entry in self.providers['LinoProvider']['platforms']}
        self.assertEqual(lino_platforms, {'ios': '17.0', 'macos': '14.0'})
        for manifest in [self.leaves['LEAPProvider'], self.leap_owner]:
            platforms = {entry['platformName']: entry['version'] for entry in manifest['platforms']}
            self.assertEqual(platforms['ios'], '17.0')
            self.assertEqual(platforms['macos'], '15.0')

    def test_core_and_kernel_preserve_dependency_direction(self):
        for name, forbidden in {
            'LanguageModelCore': {'Runo', 'ChatGPTAccount', 'ChatGPTText', 'ChatGPTImage', 'ASK', 'RunoUI'},
            'RunoDomain': {'ChatGPTAccount', 'ChatGPTText', 'ChatGPTImage', 'ASK', 'RunoUI'},
        }.items():
            target = next(target for target in self.root['targets'] if target['name'] == name)
            self.assertFalse(dependency_names(target) & forbidden)
        self.assertTrue(all('sourceControl' in edge for edge in self.root['dependencies']))


if __name__ == '__main__':
    unittest.main()
