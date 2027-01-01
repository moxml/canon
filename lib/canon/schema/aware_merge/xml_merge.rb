# frozen_string_literal: true

# rubocop:disable Metrics/AbcSize, Metrics/ClassLength, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity, Metrics/ParameterLists, Naming/MethodParameterName, Naming/PredicateMethod

module Canon
  module Schema
    module AwareMerge
      # Schema-aware three-way merge over the typed XML instance model.
      #
      # The schema content model drives child alignment: xs:sequence is
      # ordered, xs:all and RELAX NG interleave are unordered, xs:choice
      # alternatives, substitution groups and xsi:type changes are
      # checked, and schema identities (xs:key/xs:unique/ID/xml:id or
      # match_by) align repeated elements. Attributes merge as an
      # expanded-name map, simple element content and attribute values
      # compare in their declared typed value spaces, and the merged
      # document is rendered as canonical XML and re-validated against
      # the schema.
      class XMLMerge
        include Helpers

        XSI_NS = "http://www.w3.org/2001/XMLSchema-instance"
        XML_NS = "http://www.w3.org/XML/1998/namespace"

        XAttr = Struct.new(:value, :present, :schema_node, :namespace_uri,
                           :qname, keyword_init: true)
        XElement = Struct.new(:name, :namespace_uri, :prefix, :attributes,
                              :children, :text, :nilled, :mixed,
                              :schema_node, :namespaces, :xsi_type,
                              :substitution_head, keyword_init: true)

        SCHEMA_IDENTITY_KINDS = %i[key unique keyref key_hint unique_hint].freeze
        ELEMENT_IDENTITY_KINDS = %i[id xml_id key key_hint unique unique_hint].freeze
        PREFERRED_IDENTITY_KINDS = %i[id xml_id key key_hint].freeze

        def initialize(ir, options)
          @ir = ir
          @tolerance = options[:tolerance]
          @unicode_normalization = options[:unicode_normalization]
          @match_by_spec = options[:match_by_spec]
          @classifier = options[:classifier]
        end

        def merge(base, ours, theirs)
          base_doc = AwareMerge.build_typed(base, :xml, @ir)
          ours_doc = AwareMerge.build_typed(ours, :xml, @ir)
          theirs_doc = AwareMerge.build_typed(theirs, :xml, @ir)
          conflicts = []
          merged = merge_elements(
            base_doc.root, ours_doc.root, theirs_doc.root,
            path: base_doc.root.path, conflicts: conflicts,
            identity_key: nil, required: true
          )
          root = merged || xelement_from_typed(ours_doc.root)
          xml = serialize_element(root, {})
          validate_merged(xml, base_doc, ours_doc, theirs_doc, conflicts)
          conflicts = sort_and_uniquify_conflicts(conflicts)
          canonical = Canon::Xml::C14n.canonicalize(xml)
          Canon::Merge::Result.new(
            merged: canonical,
            conflicts: conflicts,
            format: :xml,
            schema: @ir,
          )
        end

        private

        def effective_schema(node)
          return nil unless node
          return @ir.resolve_ref(node.ref) || node if
            node.kind == :ref && node.ref

          node
        end

        def xelement_from_typed(node)
          attributes = {}
          node.attributes.each do |name, attr|
            attributes[name] = XAttr.new(
              value: attr.raw_value, present: attr.present?,
              schema_node: attr.schema_node,
              namespace_uri: attr.namespace_uri, qname: attr.qname
            )
          end
          XElement.new(
            name: node.name,
            namespace_uri: node.namespace_uri,
            prefix: node.prefix,
            attributes: attributes,
            children: node.children.map { |child| xelement_from_typed(child) },
            text: node.text.to_s,
            nilled: node.nilled?,
            mixed: node.mixed?,
            schema_node: node.schema_node,
            namespaces: node.namespaces,
            xsi_type: node.xsi_type,
            substitution_head: node.substitution_head,
          )
        end

        # --- element merge ------------------------------------------------------

        def merge_elements(base, ours, theirs, path:, conflicts:,
                           identity_key:, required: true)
          if base.nil? || ours.nil? || theirs.nil?
            return merge_element_orphans(base, ours, theirs, path: path,
                                                             conflicts: conflicts,
                                                             identity_key: identity_key,
                                                             required: required)
          end

          schema = effective_schema(
            base.schema_node || ours.schema_node || theirs.schema_node,
          )
          name_outcome = reconcile_element_name(
            base, ours, theirs, path: path, schema: schema,
                                conflicts: conflicts, identity_key: identity_key
          )
          return name_outcome if name_outcome.is_a?(XElement)

          chosen_schema = effective_schema(name_outcome[:schema] || schema)
          xsi_outcome = reconcile_xsi_type(
            base, ours, theirs, path: path, schema: chosen_schema,
                                conflicts: conflicts, identity_key: identity_key
          )
          return xsi_outcome if xsi_outcome.is_a?(XElement)

          merged_schema = xsi_outcome[:schema]
          merged_xsi_type = xsi_outcome[:xsi_type]
          attributes = merge_attributes(
            base, ours, theirs, schema: merged_schema, path: path,
                                conflicts: conflicts, identity_key: identity_key
          )
          return nil if attributes == :deleted

          nilled, nilled_conflict = reconcile_nilled(
            base, ours, theirs, path: path, schema: merged_schema,
                                conflicts: conflicts, identity_key: identity_key
          )
          if nilled_conflict
            return build_element_outcome(
              ours, attributes: attributes, children: [], text: "",
                    nilled: true, schema: merged_schema, xsi_type: merged_xsi_type
            )
          end
          if nilled
            return build_element_outcome(
              ours, attributes: attributes, children: [], text: "",
                    nilled: true, schema: merged_schema, xsi_type: merged_xsi_type
            )
          end

          children, text = merge_element_content(
            base, ours, theirs, path: path, schema: merged_schema,
                                conflicts: conflicts, identity_key: identity_key
          )
          build_element_outcome(
            ours, attributes: attributes, children: children, text: text,
                  nilled: false, schema: merged_schema, xsi_type: merged_xsi_type
          )
        end

        def merge_element_orphans(base, ours, theirs, path:, conflicts:,
                                  identity_key:, required:)
          if base.nil?
            if ours && theirs
              return xelement_from_typed(ours) if same_element?(ours, theirs)

              add_conflict(
                conflicts, path: path, base: nil,
                           ours: element_display(ours),
                           theirs: element_display(theirs), reason: :add_add,
                           schema_node: ours.schema_node || theirs.schema_node,
                           change_kind: :add_add, identity_key: identity_key,
                           message: "both sides added element '#{ours.name}' differently"
              )
              return xelement_from_typed(ours)
            end
            chosen = ours || theirs
            return chosen ? xelement_from_typed(chosen) : nil
          end

          if ours.nil? && theirs.nil?
            return nil
          end

          if ours.nil?
            return nil if same_element?(theirs, base)

            add_conflict(
              conflicts, path: path, base: element_display(base),
                         ours: nil, theirs: element_display(theirs),
                         reason: :modify_delete,
                         schema_node: base.schema_node || theirs.schema_node,
                         change_kind: :modify_delete, identity_key: identity_key,
                         message: "element was modified and deleted"
            )
            return nil
          end
          if theirs.nil?
            return nil if same_element?(ours, base)

            add_conflict(
              conflicts, path: path, base: element_display(base),
                         ours: element_display(ours), theirs: nil,
                         reason: :modify_delete, schema_node: base.schema_node,
                         change_kind: :modify_delete, identity_key: identity_key,
                         message: "element was modified and deleted"
            )
            return xelement_from_typed(ours)
          end

          merge_elements(base, ours, theirs, path: path, conflicts: conflicts,
                                             identity_key: identity_key,
                                             required: required)
        end

        def reconcile_element_name(base, ours, theirs, path:, schema:,
                                   conflicts:, identity_key:)
          names_same = ours.name == theirs.name &&
            ours.namespace_uri == theirs.namespace_uri
          return { schema: schema } if names_same

          base_matches_ours = base.name == ours.name &&
            base.namespace_uri == ours.namespace_uri
          base_matches_theirs = base.name == theirs.name &&
            base.namespace_uri == theirs.namespace_uri
          return xelement_from_typed(ours) if base_matches_theirs
          return xelement_from_typed(theirs) if base_matches_ours

          substitution = base.substitution_head || ours.substitution_head ||
            theirs.substitution_head
          reason = substitution ? :substitution : :choice_mismatch
          change_kind = substitution ? :substitution : :choice_mismatch
          add_conflict(
            conflicts, path: path, base: base.name,
                       ours: ours.name, theirs: theirs.name,
                       reason: reason, schema_node: schema,
                       change_kind: change_kind, identity_key: identity_key,
                       message: "element alternatives differ ('#{ours.name}' vs " \
                                "'#{theirs.name}')"
          )
          xelement_from_typed(ours)
        end

        def reconcile_xsi_type(base, ours, theirs, path:, schema:, conflicts:,
                               identity_key:)
          return { schema: schema, xsi_type: ours.xsi_type } if
            ours.xsi_type == theirs.xsi_type

          if ours.xsi_type == base.xsi_type
            return { schema: effective_schema(theirs.schema_node) || schema,
                     xsi_type: theirs.xsi_type }
          end
          if theirs.xsi_type == base.xsi_type
            return { schema: effective_schema(ours.schema_node) || schema,
                     xsi_type: ours.xsi_type }
          end

          add_conflict(
            conflicts, path: path, base: base.xsi_type, ours: ours.xsi_type,
                       theirs: theirs.xsi_type, reason: :type_change, schema_node: schema,
                       change_kind: :type_change, identity_key: identity_key,
                       message: "xsi:type differs (#{ours.xsi_type.inspect} vs " \
                                "#{theirs.xsi_type.inspect})"
          )
          xelement_from_typed(ours)
        end

        def reconcile_nilled(base, ours, theirs, path:, schema:, conflicts:,
                             identity_key:)
          base_nilled = base.nilled?
          ours_nilled = ours.nilled?
          theirs_nilled = theirs.nilled?
          if ours_nilled && !base_nilled && !theirs_nilled &&
              !same_element_content?(base, theirs)
            add_conflict(
              conflicts, path: path, base: element_display(base),
                         ours: nil, theirs: element_display(theirs),
                         reason: :nil_mismatch, schema_node: schema,
                         change_kind: :nil_mismatch, identity_key: identity_key,
                         message: "one side set xsi:nil while the other modified content"
            )
            return [true, true]
          end
          if theirs_nilled && !base_nilled && !ours_nilled &&
              !same_element_content?(base, ours)
            add_conflict(
              conflicts, path: path, base: element_display(base),
                         ours: element_display(ours), theirs: nil,
                         reason: :nil_mismatch, schema_node: schema,
                         change_kind: :nil_mismatch, identity_key: identity_key,
                         message: "one side set xsi:nil while the other modified content"
            )
            return [true, true]
          end

          nilled = if ours_nilled == theirs_nilled
                     ours_nilled
                   elsif ours_nilled == base_nilled
                     theirs_nilled
                   elsif theirs_nilled == base_nilled
                     ours_nilled
                   else
                     ours_nilled
                   end
          [nilled, false]
        end

        # --- attributes ---------------------------------------------------------

        def merge_attributes(base, ours, theirs, schema:, path:, conflicts:,
                             identity_key:)
          base_attrs = attribute_states(base)
          ours_attrs = attribute_states(ours)
          theirs_attrs = attribute_states(theirs)
          names = (base_attrs.keys | ours_attrs.keys | theirs_attrs.keys)
          merged = {}
          names.each do |name|
            attr_schema = effective_schema(
              schema&.properties&.[](name) ||
                base_attrs[name]&.[](:schema_node) ||
                ours_attrs[name]&.[](:schema_node) ||
                theirs_attrs[name]&.[](:schema_node),
            )
            attr_path = "#{path}/@#{name}"
            outcome = merge_attribute_state(
              base_attrs[name], ours_attrs[name], theirs_attrs[name],
              name: name, path: attr_path, schema: attr_schema,
              namespaces: ours.namespaces, conflicts: conflicts,
              identity_key: identity_key
            )
            enforce_attribute_required(
              outcome, base_attrs[name], ours_attrs[name], theirs_attrs[name],
              name: name, path: attr_path, schema: attr_schema,
              conflicts: conflicts, identity_key: identity_key
            )
            next if outcome == :deleted

            merged[name] = outcome if outcome
          end
          merged
        end

        def attribute_states(node)
          node.attributes.each_with_object({}) do |(name, attr), out|
            out[name] = {
              value: attr.raw_value,
              present: attr.present?,
              schema_node: attr.schema_node,
              namespace_uri: attr.namespace_uri,
              qname: attr.qname,
            }
          end
        end

        def merge_attribute_state(base, ours, theirs, name:, path:, schema:,
                                  namespaces:, conflicts:, identity_key:)
          base_value = base ? base[:value] : absent
          ours_value = ours ? ours[:value] : absent
          theirs_value = theirs ? theirs[:value] : absent
          explicit = [base, ours, theirs].map do |state|
            !state.nil? && state[:present]
          end
          same = lambda do |left, right|
            attribute_values_equal?(left ? left[:value] : absent,
                                    right ? right[:value] : absent,
                                    schema, namespaces)
          end

          if same.call(ours, theirs)
            present = merge_presence(explicit[0], explicit[1], explicit[2])
            present = false if absent?(ours_value)
            return attribute_result(ours, theirs, base, ours_value, present)
          end
          if same.call(ours, base)
            present = if same.call(theirs, base)
                        merge_presence(explicit[0], explicit[1], explicit[2])
                      else
                        explicit[2]
                      end
            present = false if absent?(theirs_value)
            return attribute_result(theirs, ours, base, theirs_value, present)
          end
          if same.call(theirs, base)
            present = explicit[1]
            present = false if absent?(ours_value)
            return attribute_result(ours, theirs, base, ours_value, present)
          end

          if absent?(base_value)
            add_conflict(
              conflicts, path: path, base: nil, ours: ours_value,
                         theirs: theirs_value, reason: :add_add, schema_node: schema,
                         change_kind: :add_add, identity_key: identity_key,
                         message: "both sides added attribute '@#{name}' differently"
            )
            return attribute_result(ours, theirs, base, ours_value, true)
          end

          reason = if absent?(ours_value) || absent?(theirs_value)
                     :modify_delete
                   else
                     :value
                   end
          change_kind = if reason == :modify_delete
                          :modify_delete
                        elsif attribute_typed?(schema)
                          :typed_value
                        else
                          :value
                        end
          add_conflict(
            conflicts, path: path, base: base_value, ours: ours_value,
                       theirs: theirs_value, reason: reason, schema_node: schema,
                       change_kind: change_kind, identity_key: identity_key,
                       message: "attribute '@#{name}' differs between sides"
          )
          return :deleted if absent?(ours_value)

          attribute_result(ours, theirs, base, ours_value, true)
        end

        def attribute_result(chosen, _other, _base, value, present)
          return :deleted if absent?(value) || !present

          {
            value: value, present: true, schema_node: chosen&.[](:schema_node),
            namespace_uri: chosen&.[](:namespace_uri),
            qname: chosen&.[](:qname)
          }
        end

        def enforce_attribute_required(outcome, base, ours, theirs, name:,
                                       path:, schema:, conflicts:,
                                       identity_key:)
          return unless schema&.cardinality&.required?
          return unless outcome == :deleted || outcome.nil?

          base_value = base ? base[:value] : nil
          ours_value = ours ? ours[:value] : nil
          theirs_value = theirs ? theirs[:value] : nil
          add_conflict(
            conflicts, path: path, base: base_value, ours: ours_value,
                       theirs: theirs_value, reason: :required, schema_node: schema,
                       schema_required: true, change_kind: :missing_required,
                       identity_key: identity_key,
                       message: "required attribute '@#{name}' is missing"
          )
        end

        def attribute_values_equal?(left, right, schema, _namespaces)
          return true if absent?(left) && absent?(right)
          return false if absent?(left) || absent?(right)

          scalar_compare(left.to_s, right.to_s, schema, lexical: true)
            .equivalent?
        end

        def attribute_typed?(schema)
          space = schema&.value_space || schema&.datatype&.value_space
          space && space.kind != :any
        end

        # --- element content ----------------------------------------------------

        def merge_element_content(base, ours, theirs, path:, schema:,
                                  conflicts:, identity_key:)
          if base.children.empty? && ours.children.empty? &&
              theirs.children.empty?
            return merge_simple_content(base, ours, theirs, path: path,
                                                            schema: schema,
                                                            conflicts: conflicts,
                                                            identity_key: identity_key)
          end

          children = merge_child_elements(base, ours, theirs, path: path,
                                                              schema: schema,
                                                              conflicts: conflicts,
                                                              identity_key: identity_key)
          text = if schema&.metadata&.[](:mixed) || base.mixed? ||
              ours.mixed? || theirs.mixed?
                   merge_mixed_text(base, ours, theirs, path: path,
                                                        schema: schema,
                                                        conflicts: conflicts,
                                                        identity_key: identity_key)
                 else
                   ""
                 end
          [children, text]
        end

        def merge_simple_content(base, ours, theirs, path:, schema:, conflicts:,
                                 identity_key:)
          states = [base, ours, theirs].map do |node|
            {
              value: simple_text_value(node),
              present: !node.defaulted?,
            }
          end
          base_state, ours_state, theirs_state = states
          equal = lambda do |left, right|
            scalar_compare(left[:value], right[:value], schema,
                           lexical: true).equivalent?
          end
          if equal.call(ours_state, theirs_state)
            present = if equal.call(ours_state, base_state)
                        merge_presence(base_state[:present],
                                       ours_state[:present],
                                       theirs_state[:present])
                      else
                        ours_state[:present]
                      end
            return [[], present ? ours_state[:value] : ""]
          end
          if equal.call(ours_state, base_state)
            present = if equal.call(theirs_state, base_state)
                        merge_presence(base_state[:present], ours_state[:present],
                                       theirs_state[:present])
                      else
                        theirs_state[:present]
                      end
            return [[], present ? theirs_state[:value] : ""]
          end
          if equal.call(theirs_state, base_state)
            return [[], ours_state[:present] ? ours_state[:value] : ""]
          end

          change_kind = if schema&.value_space && schema.value_space.kind != :any
                          :typed_value
                        else
                          :value
                        end
          add_conflict(
            conflicts, path: path, base: base_state[:value],
                       ours: ours_state[:value], theirs: theirs_state[:value],
                       reason: :value, schema_node: schema,
                       change_kind: change_kind, identity_key: identity_key,
                       message: "both sides changed the element value differently"
          )
          [[], ours_state[:value]]
        end

        def simple_text_value(node)
          raw = node.raw_value
          raw.nil? ? node.text.to_s : raw.to_s
        end

        def merge_mixed_text(base, ours, theirs, path:, schema:, conflicts:,
                             identity_key:)
          states = [base, ours, theirs].map { |node| node.text.to_s }
          return states[1] if states[1] == states[2]
          return states[2] if states[1] == states[0]
          return states[1] if states[2] == states[0]

          add_conflict(
            conflicts, path: "#{path}/text()", base: states[0],
                       ours: states[1], theirs: states[2], reason: :value,
                       schema_node: schema, change_kind: :typed_value,
                       identity_key: identity_key,
                       message: "both sides changed the mixed text content differently"
          )
          states[1]
        end

        # --- children: groups, choices, ordering --------------------------------

        def merge_child_elements(base, ours, theirs, path:, schema:,
                                 conflicts:, identity_key:)
          entries = flatten_entries(schema)
          entries_by_name = entries.group_by { |entry| entry[:name] }
          groups = {
            base: group_children(base),
            ours: group_children(ours),
            theirs: group_children(theirs),
          }
          conflict_choice_ids = detect_choice_conflicts(
            entries, groups, path, schema, conflicts, identity_key
          )
          active_slots = active_slot_names(groups, entries_by_name,
                                           conflict_choice_ids)
          outputs = {}
          active_slots.each do |slot|
            group_entry = (entries_by_name[slot] || []).first
            child_schema = effective_schema(
              group_entry&.fetch(:node, nil) ||
                first_group_node(groups, slot)&.schema_node,
            )
            merged = merge_child_group(
              groups[:base][slot] || [],
              groups[:ours][slot] || [],
              groups[:theirs][slot] || [],
              slot: slot, path: path, schema: schema,
              child_schema: child_schema, conflicts: conflicts,
              identity_key: identity_key
            )
            merged = enforce_element_group_required(
              merged, groups, slot, group_entry, path: path,
                                                 child_schema: child_schema, conflicts: conflicts,
                                                 identity_key: identity_key
            )
            outputs[slot] = merged unless merged.empty?
          end
          order_slots(outputs.keys, groups, path, schema, conflicts,
                      identity_key).flat_map { |slot| outputs[slot] || [] }
        end

        def group_children(node)
          groups = {}
          node.children.each do |child|
            slot = child.substitution_head || child.name
            (groups[slot] ||= []) << child
          end
          groups
        end

        def first_group_node(groups, slot)
          %i[base ours theirs].each do |side|
            node = groups[side][slot]&.first
            return node if node
          end
          nil
        end

        def detect_choice_conflicts(entries, groups, path, schema, conflicts,
                                    identity_key)
          conflicted = {}
          entries.select { |entry| entry[:choice_id] }
            .group_by { |entry| entry[:choice_id] }.each do |choice_id, list|
              names = list.map { |entry| entry[:name] }.uniq
              base_choice = choice_selection(groups[:base], names)
              ours_choice = choice_selection(groups[:ours], names)
              theirs_choice = choice_selection(groups[:theirs], names)
              next if ours_choice == theirs_choice ||
                ours_choice == base_choice ||
                theirs_choice == base_choice

              conflicted[choice_id] = ours_choice
              add_conflict(
                conflicts, path: path, base: base_choice,
                           ours: ours_choice, theirs: theirs_choice,
                           reason: :choice_mismatch, schema_node: schema,
                           change_kind: :choice_mismatch, identity_key: identity_key,
                           message: "choice alternative differs (#{ours_choice.join(',')} " \
                                    "vs #{theirs_choice.join(',')})"
              )
            end
          conflicted
        end

        def choice_selection(side_groups, names)
          names.select do |name|
            side_groups[name] && !side_groups[name].empty?
          end.sort
        end

        def active_slot_names(groups, entries_by_name, conflict_choice_ids)
          all = (groups[:base].keys | groups[:ours].keys |
            groups[:theirs].keys)
          all.reject do |slot|
            entry = (entries_by_name[slot] || []).first
            cid = entry && entry[:choice_id]
            cid && conflict_choice_ids.key?(cid) &&
              !(groups[:ours][slot] && !groups[:ours][slot].empty?)
          end
        end

        def merge_child_group(base_group, ours_group, theirs_group, slot:,
                              path:, schema:, child_schema:, conflicts:,
                              identity_key:)
          identity = group_identity(schema, slot, base_group, ours_group,
                                    theirs_group, child_schema)
          if identity && all_group_keyed?(identity, base_group, ours_group,
                                          theirs_group)
            merge_keyed_group(base_group, ours_group, theirs_group,
                              slot: slot, path: path,
                              child_schema: child_schema,
                              identity: identity, conflicts: conflicts,
                              identity_key: identity_key)
          else
            merge_positional_group(base_group, ours_group, theirs_group,
                                   slot: slot, path: path,
                                   schema: schema,
                                   child_schema: child_schema,
                                   conflicts: conflicts,
                                   identity_key: identity_key)
          end
        end

        def merge_positional_group(base_group, ours_group, theirs_group,
                                   slot:, path:, schema:, child_schema:,
                                   conflicts:, identity_key:)
          if same_group?(base_group, ours_group) &&
              same_group?(base_group, theirs_group)
            return ours_group.map { |node| xelement_from_typed(node) }
          end
          if same_group?(ours_group, theirs_group)
            return ours_group.map { |node| xelement_from_typed(node) }
          end
          if same_group?(ours_group, base_group)
            return theirs_group.map { |node| xelement_from_typed(node) }
          end
          if same_group?(theirs_group, base_group)
            return ours_group.map { |node| xelement_from_typed(node) }
          end

          if base_group.length == ours_group.length &&
              base_group.length == theirs_group.length
            return base_group.each_with_index.filter_map do |base_node, index|
              ours_node = ours_group[index]
              theirs_node = theirs_group[index]
              merged = merge_elements(
                base_node, ours_node, theirs_node,
                path: xml_child_path(path, slot, index + 1),
                conflicts: conflicts, identity_key: identity_key
              )
              merged
            end
          end

          if base_group.empty? && ours_group.length == theirs_group.length
            return ours_group.each_with_index.filter_map do |ours_node, index|
              theirs_node = theirs_group[index]
              merge_added_elements(ours_node, theirs_node,
                                   path: xml_child_path(path, slot, index + 1),
                                   conflicts: conflicts,
                                   identity_key: identity_key)
            end
          end

          if !base_group.empty? && ours_group.empty? &&
              !same_group?(base_group, theirs_group)
            add_conflict(
              conflicts, path: xml_child_path(path, slot, 1),
                         base: group_display(base_group), ours: [],
                         theirs: group_display(theirs_group), reason: :modify_delete,
                         schema_node: child_schema || schema, change_kind: :modify_delete,
                         identity_key: identity_key,
                         message: "element '#{slot}' was modified and deleted"
            )
            return []
          end
          if !base_group.empty? && theirs_group.empty? &&
              !same_group?(base_group, ours_group)
            add_conflict(
              conflicts, path: xml_child_path(path, slot, 1),
                         base: group_display(base_group),
                         ours: group_display(ours_group), theirs: [],
                         reason: :modify_delete,
                         schema_node: child_schema || schema, change_kind: :modify_delete,
                         identity_key: identity_key,
                         message: "element '#{slot}' was modified and deleted"
            )
            return ours_group.map { |node| xelement_from_typed(node) }
          end

          add_conflict(
            conflicts, path: path,
                       base: group_display(base_group),
                       ours: group_display(ours_group),
                       theirs: group_display(theirs_group),
                       reason: :sequence_overlap, schema_node: schema,
                       change_kind: :sequence_overlap, identity_key: identity_key,
                       message: "repeated element '#{slot}' edits overlap"
          )
          ours_group.map { |node| xelement_from_typed(node) }
        end

        def merge_added_elements(ours, theirs, path:, conflicts:,
                                 identity_key:)
          return xelement_from_typed(ours) if same_element?(ours, theirs)

          add_conflict(
            conflicts, path: path, base: nil,
                       ours: element_display(ours), theirs: element_display(theirs),
                       reason: :add_add, schema_node: ours.schema_node || theirs.schema_node,
                       change_kind: :add_add, identity_key: identity_key,
                       message: "both sides added element '#{ours.name}' differently"
          )
          xelement_from_typed(ours)
        end

        def same_group?(left, right)
          return false unless left.length == right.length

          left.zip(right).all? do |left_node, right_node|
            same_element?(left_node, right_node)
          end
        end

        def group_display(group)
          group.map { |node| element_display(node) }
        end

        def element_display(node)
          return nil if node.nil?
          return nil if node.nilled?

          raw = node.raw_value
          raw = node.text if raw.nil?
          raw.nil? ? node.name : raw.to_s
        end

        # --- group identity and keyed merge ------------------------------------

        def group_identity(schema, slot, base_group, ours_group, theirs_group,
                           child_schema)
          if @match_by_spec&.attribute?
            identity = {
              fields: ["@#{@match_by_spec.name}"],
              display_field: @match_by_spec.display,
              name: @match_by_spec.display,
              source: :match_by,
              unordered: @match_by_spec.unordered,
            }
            return identity if any_keyed?(identity, base_group, ours_group,
                                          theirs_group)
          end

          parent_identity = schema&.identities&.find do |identity|
            SCHEMA_IDENTITY_KINDS.include?(identity.kind) &&
              !identity.fields.empty? &&
              selector_name(identity.selector) == slot
          end
          if parent_identity
            identity = {
              fields: parent_identity.fields,
              display_field: parent_identity.fields.join(","),
              name: parent_identity.name,
              source: :schema,
              unordered: false,
            }
            return identity if any_keyed?(identity, base_group, ours_group,
                                          theirs_group)
          end

          child_identity = child_group_identity(child_schema)
          return nil unless child_identity

          identity = {
            fields: child_identity.fields,
            display_field: child_identity.fields.join(","),
            name: child_identity.name,
            source: :schema,
            unordered: false,
          }
          if any_keyed?(identity, base_group, ours_group, theirs_group)
            identity
          end
        end

        def child_group_identity(schema)
          return nil unless schema

          candidates = schema.identities.select do |identity|
            ELEMENT_IDENTITY_KINDS.include?(identity.kind) &&
              !identity.fields.empty? && identity.selector.nil?
          end
          candidates.min_by do |identity|
            PREFERRED_IDENTITY_KINDS.include?(identity.kind) ? 0 : 1
          end
        end

        def any_keyed?(identity, *groups)
          groups.any? do |group|
            group.any? { |node| group_node_identity(node, identity) }
          end
        end

        def all_group_keyed?(identity, *groups)
          groups.all? do |group|
            group.all? { |node| group_node_identity(node, identity) }
          end
        end

        def group_node_identity(node, identity)
          values = identity[:fields].map do |field|
            xml_identity_field_value(node, field)
          end
          return nil if values.any?(&:nil?)

          key = values.join("\u0000")
          display = values.join(",")
          [key, display, "#{identity[:display_field]}=#{display}"]
        end

        def xml_identity_field_value(node, field)
          text = field.to_s.strip
          return nil if text.empty?
          if text.start_with?("@")
            return attribute_identity_value(node,
                                            text.delete_prefix("@"))
          end

          segments = text.split("/")
          current = node
          segments.each do |segment|
            if segment.start_with?("@")
              attr = current.attributes[local_part(segment.delete_prefix("@"))]
              return attr&.raw_value
            end
            current = current.children.find do |child|
              child.name == local_part(segment)
            end
            return nil unless current
          end
          value = if current.raw_value.nil?
                    current.text.to_s
                  else
                    current.raw_value.to_s
                  end
          value = value.strip
          value.empty? ? nil : value
        end

        def attribute_identity_value(node, name)
          attr = node.attributes[local_part(name)]
          return nil unless attr

          value = attr.raw_value.to_s
          value.empty? ? nil : value
        end

        def selector_name(selector)
          return nil if selector.nil? || selector.strip.empty?

          text = selector.to_s.strip
          text = text.delete_prefix(".//").delete_prefix("//")
          last = text.split("/").last.to_s
          return "*" if last == "*"

          local_part(last)
        end

        def merge_keyed_group(base_group, ours_group, theirs_group, slot:,
                              path:, child_schema:, identity:, conflicts:,
                              identity_key:)
          base_entries = xml_keyed_entries(base_group, identity)
          ours_entries = xml_keyed_entries(ours_group, identity)
          theirs_entries = xml_keyed_entries(theirs_group, identity)
          merged = {}
          labels = {}
          keys = (base_entries.keys | ours_entries.keys |
            theirs_entries.keys)
          keys.each do |key|
            entry = ours_entries[key] || theirs_entries[key] ||
              base_entries[key]
            label = entry[:label]
            labels[key] = label
            item_path = xml_child_path(path, slot, 0, display: label)
            outcome = merge_keyed_element_entry(
              base_entries[key], ours_entries[key], theirs_entries[key],
              path: item_path, child_schema: child_schema, label: label,
              conflicts: conflicts
            )
            merged[key] = outcome if outcome
          end
          order = keyed_element_order(base_entries.keys, ours_entries.keys,
                                      theirs_entries.keys, merged.keys,
                                      labels, path, child_schema, conflicts,
                                      identity_key)
          order.filter_map { |key| merged[key] }
        end

        def xml_keyed_entries(group, identity)
          entries = {}
          group.each do |node|
            found = group_node_identity(node, identity)
            next unless found

            key, _display, label = found
            entries[key] ||= { node: node, label: label }
          end
          entries
        end

        def merge_keyed_element_entry(base_entry, ours_entry, theirs_entry,
                                      path:, child_schema:, label:,
                                      conflicts:)
          base_node = base_entry&.fetch(:node, nil)
          ours_node = ours_entry&.fetch(:node, nil)
          theirs_node = theirs_entry&.fetch(:node, nil)
          if base_node.nil?
            if ours_node && theirs_node
              return xelement_from_typed(ours_node) if
                same_element?(ours_node, theirs_node)

              add_conflict(
                conflicts, path: path, base: nil,
                           ours: element_display(ours_node),
                           theirs: element_display(theirs_node),
                           reason: :add_add,
                           schema_node: child_schema || ours_node.schema_node,
                           change_kind: :add_add, identity_key: label,
                           message: "keyed element #{label} was added differently"
              )
              return xelement_from_typed(ours_node)
            end
            node = ours_node || theirs_node
            return node ? xelement_from_typed(node) : nil
          end
          return nil if ours_node.nil? && theirs_node.nil?

          if ours_node.nil?
            return nil if same_element?(theirs_node, base_node)

            add_conflict(
              conflicts, path: path, base: element_display(base_node),
                         ours: nil, theirs: element_display(theirs_node),
                         reason: :modify_delete,
                         schema_node: child_schema || base_node.schema_node,
                         change_kind: :modify_delete, identity_key: label,
                         message: "keyed element #{label} was modified and deleted"
            )
            return nil
          end
          if theirs_node.nil?
            return nil if same_element?(ours_node, base_node)

            add_conflict(
              conflicts, path: path, base: element_display(base_node),
                         ours: element_display(ours_node), theirs: nil,
                         reason: :modify_delete,
                         schema_node: child_schema || base_node.schema_node,
                         change_kind: :modify_delete, identity_key: label,
                         message: "keyed element #{label} was modified and deleted"
            )
            return xelement_from_typed(ours_node)
          end

          merge_elements(base_node, ours_node, theirs_node, path: path,
                                                            conflicts: conflicts,
                                                            identity_key: label)
        end

        def keyed_element_order(base_order, ours_order, theirs_order,
                                survivors, _labels, path, schema, conflicts,
                                identity_key)
          base_keys = base_order & survivors
          ours_base = ours_order.select { |key| base_keys.include?(key) }
          theirs_base = theirs_order.select { |key| base_keys.include?(key) }
          unordered = schema&.unordered? || schema&.content_model&.kind == :all
          both_unchanged = ours_base == base_keys && theirs_base == base_keys
          chosen = if both_unchanged
                     base_keys.dup
                   elsif ours_base == theirs_base
                     ours_order & survivors
                   elsif ours_base == base_keys
                     theirs_order & survivors
                   elsif theirs_base == base_keys
                     ours_order & survivors
                   elsif unordered
                     ours_order & survivors
                   else
                     add_conflict(
                       conflicts, path: path, base: base_order,
                                  ours: ours_order, theirs: theirs_order,
                                  reason: :sequence_overlap, schema_node: schema,
                                  change_kind: :sequence_overlap,
                                  identity_key: identity_key,
                                  message: "keyed element order changed differently on both sides"
                     )
                     ours_order & survivors
                   end
          chosen = insert_missing_order(chosen, ours_order, survivors)
          insert_missing_order(chosen, theirs_order, survivors)
        end

        def insert_missing_order(order, reference, survivors)
          (reference & survivors).each do |key|
            next if order.include?(key)

            ref_index = reference.index(key)
            predecessor = reference[0...ref_index].reverse.find do |item|
              order.include?(item)
            end
            position = predecessor ? order.index(predecessor) + 1 : 0
            order.insert(position, key)
          end
          order
        end

        # --- ordering and required groups --------------------------------------

        def order_slots(merged_slots, groups, path, schema, conflicts,
                        identity_key)
          base_order = (groups[:base].keys & merged_slots)
          ours_order = (groups[:ours].keys & merged_slots)
          theirs_order = (groups[:theirs].keys & merged_slots)
          base_common = base_order
          ours_base = ours_order.select { |slot| base_common.include?(slot) }
          theirs_base = theirs_order.select { |slot| base_common.include?(slot) }
          unordered = unordered_content_model?(schema)
          both_unchanged = ours_base == base_common &&
            theirs_base == base_common
          chosen = if both_unchanged
                     base_common.dup
                   elsif ours_base == theirs_base
                     ours_order.dup
                   elsif ours_base == base_common
                     theirs_order.dup
                   elsif theirs_base == base_common
                     ours_order.dup
                   elsif unordered
                     ours_order.dup
                   else
                     add_conflict(
                       conflicts, path: path, base: base_order,
                                  ours: ours_order, theirs: theirs_order,
                                  reason: :sequence_overlap, schema_node: schema,
                                  change_kind: :sequence_overlap,
                                  identity_key: identity_key,
                                  message: "element order changed differently on both sides"
                     )
                     ours_order.dup
                   end
          chosen = insert_missing_order(chosen, ours_order, merged_slots)
          insert_missing_order(chosen, theirs_order, merged_slots)
        end

        def unordered_content_model?(schema)
          return true if schema&.ordering == :unordered
          return false unless schema&.content_model

          schema.content_model.kind == :all
        end

        def enforce_element_group_required(merged, groups, slot, entry,
                                           path:, child_schema:, conflicts:,
                                           identity_key:)
          return merged unless merged.empty?
          return merged unless entry && entry[:cardinality].required?
          return merged if entry[:choice_id]

          base_group = groups[:base][slot] || []
          ours_group = groups[:ours][slot] || []
          theirs_group = groups[:theirs][slot] || []
          return merged if base_group.empty? && ours_group.empty? &&
            theirs_group.empty?

          add_conflict(
            conflicts, path: xml_child_path(path, slot, 1),
                       base: group_display(base_group),
                       ours: group_display(ours_group),
                       theirs: group_display(theirs_group),
                       reason: :required, schema_node: child_schema || entry[:node],
                       schema_required: true, change_kind: :missing_required,
                       identity_key: identity_key,
                       message: "required element '#{slot}' is missing"
          )
          ours_group.map { |node| xelement_from_typed(node) }
        end

        # --- equality -----------------------------------------------------------

        def same_element?(left, right)
          return true if left.equal?(right)
          return false if left.nil? || right.nil?
          return false unless left.name == right.name &&
            left.namespace_uri == right.namespace_uri &&
            left.xsi_type == right.xsi_type &&
            left.nilled? == right.nilled? &&
            left.substitution_head == right.substitution_head

          return false unless same_attributes?(left, right)

          if left.nilled?
            return left.text.to_s == right.text.to_s
          end

          if left.children.empty? && right.children.empty?
            return scalar_compare(simple_text_value(left),
                                  simple_text_value(right),
                                  left.schema_node || right.schema_node,
                                  lexical: true).equivalent?
          end

          return false unless left.children.length == right.children.length
          return false unless left.children.zip(right.children).all? do |child_l, child_r|
            same_element?(child_l, child_r)
          end

          if left.mixed? || right.mixed?
            return left.text.to_s == right.text.to_s
          end

          true
        end

        def same_element_content?(left, right)
          return false if left.nil? || right.nil?

          same_element?(left, right)
        end

        def same_attributes?(left, right)
          names = left.attributes.keys | right.attributes.keys
          names.all? do |name|
            left_attr = left.attributes[name]
            right_attr = right.attributes[name]
            if left_attr.nil? || right_attr.nil?
              false
            else
              schema = left_attr.schema_node || right_attr.schema_node
              scalar_compare(left_attr.raw_value.to_s,
                             right_attr.raw_value.to_s, schema,
                             lexical: true).equivalent?
            end
          end
        end

        # --- child path helpers and content model flattening -------------------

        def xml_child_path(parent_path, name, index, display: nil)
          suffix = display ? "[#{display}]" : "[#{index}]"
          "#{parent_path}/#{name}#{suffix}"
        end

        def flatten_entries(schema)
          return [] unless schema&.content_model

          entries = []
          counter = [0]
          flatten_model(schema.content_model, entries, counter, nil, false,
                        schema.content_model.cardinality)
          entries
        end

        def flatten_model(model, entries, counter, choice_id, unordered,
                          inherited_cardinality)
          return unless model

          unordered ||= model.kind == :all
          if model.kind == :choice
            cid = choice_id || begin
              counter[0] += 1
              "choice-#{counter[0]}"
            end
            model.children.each do |child|
              flatten_child(child, entries, counter, cid, unordered,
                            model.cardinality)
            end
          else
            model.children.each do |child|
              flatten_child(child, entries, counter, choice_id, unordered,
                            inherited_cardinality)
            end
          end
        end

        def flatten_child(child, entries, counter, choice_id, unordered,
                          inherited_cardinality)
          if child.is_a?(ContentModel)
            flatten_model(child, entries, counter, choice_id, unordered,
                          inherited_cardinality)
            return
          end
          case child.kind
          when :group, :group_ref, :mixed
            model = child.content_model
            return unless model

            flatten_model(model, entries, counter, choice_id,
                          unordered || model.kind == :all, child.cardinality)
          when :element
            entries << {
              name: child.name,
              node: child,
              object_id: child.object_id,
              cardinality: effective_cardinality(child.cardinality,
                                                 inherited_cardinality),
              order: entries.length,
              choice_id: choice_id,
              unordered: unordered,
            }
          end
        end

        def effective_cardinality(element_card, group_card)
          return element_card unless group_card
          return element_card if group_card.min <= 1 &&
            group_card.max == 1

          min = element_card.min
          max = if element_card.max.nil? || group_card.max.nil?
                  nil
                else
                  element_card.max * group_card.max
                end
          Cardinality.new(min: min, max: max)
        end

        def local_part(name)
          name.to_s.split(":").last
        end

        # --- output construction and serialization -----------------------------

        def build_element_outcome(source, attributes:, children:, text:,
                                  nilled:, schema:, xsi_type:)
          attrs = {}
          attributes.each do |name, state|
            attrs[name] = if state.is_a?(XAttr)
                            state
                          else
                            XAttr.new(
                              value: state[:value], present: true,
                              schema_node: state[:schema_node],
                              namespace_uri: state[:namespace_uri], qname: state[:qname]
                            )
                          end
          end
          XElement.new(
            name: source.name,
            namespace_uri: source.namespace_uri,
            prefix: source.prefix,
            attributes: attrs,
            children: children,
            text: text.to_s,
            nilled: nilled,
            mixed: source.mixed?,
            schema_node: schema || source.schema_node,
            namespaces: source.namespaces,
            xsi_type: xsi_type,
            substitution_head: source.substitution_head,
          )
        end

        def serialize_element(element, inherited_scope)
          scope = inherited_scope.dup
          declarations = {}
          prefix = element.prefix.to_s
          declare_element_namespace(element, prefix, scope, declarations)
          attr_fragments = []
          element.attributes.each do |name, attr|
            next unless attr.present

            qname = attr.qname && !attr.qname.to_s.empty? ? attr.qname.to_s : name
            attr_prefix = qname.include?(":") ? qname.split(":", 2).first : ""
            if !attr_prefix.empty? && attr_prefix != "xml"
              uri = attr.namespace_uri ||
                element.namespaces[attr_prefix]
              if uri && scope[attr_prefix] != uri
                declarations[attr_prefix] = uri
                scope[attr_prefix] = uri
              end
            end
            attr_fragments << "#{qname}=\"#{escape_attribute(attr.value)}\""
          end
          if element.nilled
            unless scope["xsi"] == XSI_NS
              declarations["xsi"] = XSI_NS
              scope["xsi"] = XSI_NS
            end
            attr_fragments << "xsi:nil=\"true\""
          end
          if element.xsi_type && !element.xsi_type.to_s.empty?
            unless scope["xsi"] == XSI_NS
              declarations["xsi"] = XSI_NS
              scope["xsi"] = XSI_NS
            end
            attr_fragments << "xsi:type=\"#{escape_attribute(element.xsi_type)}\""
          end
          declaration_fragments = declarations.sort_by(&:first).map do |p, uri|
            if p.empty?
              "xmlns=\"#{escape_attribute(uri)}\""
            else
              "xmlns:#{p}=\"#{escape_attribute(uri)}\""
            end
          end
          qname = prefix.empty? ? element.name : "#{prefix}:#{element.name}"
          open = ([qname] + declaration_fragments + attr_fragments)
            .join(" ")
          if element.nilled ||
              (element.children.empty? && element.text.to_s.empty?)
            return "<#{open}/>"
          end

          body = +""
          if element.children.empty?
            body << escape_text(element.text)
          else
            body << escape_text(element.text) unless element.text.to_s.empty?
            element.children.each do |child|
              body << serialize_element(child, scope)
            end
          end
          "<#{open}>#{body}</#{qname}>"
        end

        def declare_element_namespace(element, prefix, scope, declarations)
          if prefix.empty?
            if element.namespace_uri
              return if scope[""] == element.namespace_uri

              declarations[""] = element.namespace_uri
              scope[""] = element.namespace_uri
            elsif scope[""] && !scope[""].empty?
              declarations[""] = ""
              scope[""] = ""
            end
          elsif element.namespace_uri && scope[prefix] != element.namespace_uri
            declarations[prefix] = element.namespace_uri
            scope[prefix] = element.namespace_uri
          end
        end

        def escape_attribute(value)
          value.to_s
            .gsub("&", "&amp;")
            .gsub("<", "&lt;")
            .gsub(">", "&gt;")
            .gsub("\"", "&quot;")
            .gsub("\t", "&#9;")
            .gsub("\n", "&#10;")
            .gsub("\r", "&#13;")
        end

        def escape_text(value)
          value.to_s
            .gsub("&", "&amp;")
            .gsub("<", "&lt;")
            .gsub(">", "&gt;")
            .gsub("\r", "&#13;")
        end

        # --- final schema validation -------------------------------------------

        def validate_merged(xml, base_doc, ours_doc, theirs_doc, conflicts)
          document = TypedXML.build(xml, @ir)
          document.violations.each do |violation|
            reason = xml_violation_reason(violation.keyword)
            change_kind = xml_violation_change_kind(violation.keyword)
            next if conflict_exists?(conflicts, violation.path, reason,
                                     change_kind)
            next if violation.keyword.to_sym == :required &&
              required_conflict_exists?(conflicts, violation)

            schema_node = schema_node_for_path(violation.schema_path)
            add_conflict(
              conflicts, path: violation.path,
                         base: value_at_xml_doc(base_doc, violation.path),
                         ours: value_at_xml_doc(ours_doc, violation.path),
                         theirs: value_at_xml_doc(theirs_doc, violation.path),
                         reason: reason, schema_node: schema_node,
                         schema_path: violation.schema_path,
                         change_kind: change_kind,
                         message: "schema violation: #{violation.message}"
            )
          end
        end

        def conflict_exists?(conflicts, path, reason, change_kind)
          conflicts.any? do |conflict|
            conflict[:path] == path &&
              (conflict[:reason] == reason ||
                conflict[:schema_change_kind] == change_kind)
          end
        end

        def required_conflict_exists?(conflicts, violation)
          match = violation.message.match(/'([^']+)'/)
          return false unless match

          name = match[1]
          conflicts.any? do |conflict|
            next false unless conflict[:schema_change_kind] == :missing_required

            path = conflict[:path].to_s
            path.include?("/#{name}[") || path.end_with?("/@#{name}")
          end
        end

        def schema_node_for_path(schema_path)
          return @ir.root if schema_path.nil? || schema_path.empty?

          @ir.node_at(schema_path)
        rescue Canon::Error
          nil
        end

        def value_at_xml_doc(doc, path)
          node = doc.node_at(path)
          if node
            return node.raw_value.nil? ? node.text : node.raw_value
          end

          if path.include?("/@")
            element_path, attr_name = path.split("/@", 2)
            element = doc.node_at(element_path)
            return nil unless element

            attribute = element.attributes[attr_name]
            return attribute&.raw_value
          end
          nil
        rescue Canon::Error, TypeError
          nil
        end

        def xml_violation_reason(keyword)
          case keyword.to_sym
          when :required then :required
          when :fixed, :const then :fixed_violation
          when :nil then :nil_mismatch
          when :type then :type_mismatch
          when :order then :order
          when :choice then :choice_mismatch
          when :identity then :identity_violation
          when :unexpectedElement then :unexpected_element
          when :unexpectedAttribute then :unexpected_attribute
          else :facet_violation
          end
        end

        def xml_violation_change_kind(keyword)
          case keyword.to_sym
          when :required then :missing_required
          when :fixed, :const then :fixed_violation
          when :nil then :nil_mismatch
          when :type then :type_mismatch
          when :order then :order
          when :choice then :choice_mismatch
          when :identity then :identity_violation
          else :facet_violation
          end
        end

        def add_conflict(conflicts, **options)
          conflicts << conflict_entry(**options)
        end
      end
    end
  end
end

# rubocop:enable Metrics/AbcSize, Metrics/ClassLength, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity, Metrics/ParameterLists, Naming/MethodParameterName, Naming/PredicateMethod
