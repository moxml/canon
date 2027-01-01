#!/usr/bin/env ruby
# Minimal RDFS-closure stub for the external-command closure lane:
# reads N-Quads on stdin, writes the input back plus the inferred
# rdfs:subClassOf type statement for the fixture ontology.
input = STDIN.read
inferred = "<http://example.org/tom> <http://www.w3.org/1999/02/22-rdf-syntax-ns#type> <http://example.org/Animal> .\n"
STDOUT.write(input)
STDOUT.write(inferred) unless input.include?(inferred)
