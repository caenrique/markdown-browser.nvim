# ELK source availability

The Mermaid browser bundle includes **elkjs 0.12.0** and the Eclipse Layout
Kernel compiled into it. These components are redistributed under the Eclipse
Public License 2.0 (EPL-2.0). Their corresponding source is available under
that license at the following pinned revisions:

- [elkjs 0.12.0 source and build scripts](https://github.com/kieler/elkjs/tree/ff5771d7165445c42c408bb8a090c8035272218c)
- [Eclipse Layout Kernel 0.12.0 Java source](https://github.com/eclipse-elk/elk/tree/323312916048544e4e594eab3303cdb0d01e2929)

elkjs builds the Java code with GWT. The release's
[build.gradle](https://github.com/kieler/elkjs/blob/ff5771d7165445c42c408bb8a090c8035272218c/build.gradle)
identifies the build inputs. The following source is also available for runtime
library code compiled into that build:

- [GWT 2.11.0](https://github.com/gwtproject/gwt/tree/2.11.0) (Apache-2.0)
- [Guava 31.1-jre](https://github.com/google/guava/tree/v31.1) (Apache-2.0)
- EMF-GWT 2.12.4 (EPL-1.0): [common sources](https://repo.maven.apache.org/maven2/com/genmymodel/emf/gwt/emf-common/2.12.4/emf-common-2.12.4-sources.jar) and [ecore sources](https://repo.maven.apache.org/maven2/com/genmymodel/emf/gwt/emf-ecore/2.12.4/emf-ecore-2.12.4-sources.jar)
- [Eclipse Xtext and Xtend 2.36.0](https://github.com/eclipse-xtext/xtext/tree/v2.36.0) (EPL-2.0)

This plugin ships the upstream Mermaid bundle without changes. See
[third-party licenses](THIRD_PARTY_LICENSES.txt) for license texts and notices.
