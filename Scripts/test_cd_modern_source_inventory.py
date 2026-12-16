#!/usr/bin/env python3
"""Synthetic source inventory parser fixtures; no repository data."""
import unittest
from cd_modern_source_inventory import imports, target_declarations, area


class SourceInventoryTests(unittest.TestCase):
    def test_imports_include_conditional_and_selective_but_ignore_comments(self):
        source = """
// import NotReal
/* import Hidden
   /* import Nested */
   import StillHidden */
#if canImport(PooTools)
@_exported import PooTools
#endif
@testable import PTSpeed
@preconcurrency import struct Foundation.Date
public import PToolsLogging
import PToolsLogging
"""
        self.assertEqual(imports(source), ["Foundation", "PTSpeed", "PToolsLogging", "PooTools"])

    def test_areas_do_not_claim_target_membership(self):
        self.assertEqual(area("Global/BLE/A.swift"), "Global/BLE")
        self.assertEqual(area("PTSpeedTests/A.swift"), "PTSpeedTests")
        self.assertEqual(area("xp400Widget/A.swift"), "xp400Widget")

    def test_target_product_mapping_and_resource_declaration(self):
        source = (
            "/* Begin XCSwiftPackageProductDependency section */\n"
            "\t\tAA01 /* PToolsLogging */ = {\n"
            "\t\t\tisa = XCSwiftPackageProductDependency;\n"
            "\t\t\tproductName = PToolsLogging;\n"
            "\t\t};\n/* End XCSwiftPackageProductDependency section */\n"
            "/* Begin PBXResourcesBuildPhase section */\n"
            "\t\tBB01 /* Resources */ = {\n"
            "\t\t\tfiles = (\n\t\t\t\tCC01 /* Assets.xcassets in Resources */,\n\t\t\t);\n"
            "\t\t};\n/* End PBXResourcesBuildPhase section */\n"
            "/* Begin PBXNativeTarget section */\n"
            "\t\tDD01 /* PTSpeed */ = {\n"
            "\t\t\tname = PTSpeed;\n"
            "\t\t\tbuildPhases = (\n\t\t\t\tBB01 /* Resources */,\n\t\t\t);\n"
            "\t\t\tpackageProductDependencies = (\n\t\t\t\tAA01 /* PToolsLogging */,\n\t\t\t);\n"
            "\t\t};\n/* End PBXNativeTarget section */"
        )
        self.assertEqual(target_declarations(source), [{
            "target": "PTSpeed", "direct_package_products": ["PToolsLogging"],
            "declared_resource_entries": ["Assets.xcassets"], "synchronized_group_labels": [],
        }])


if __name__ == "__main__":
    unittest.main()
