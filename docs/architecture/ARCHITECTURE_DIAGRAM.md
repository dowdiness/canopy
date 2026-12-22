# System Architecture

This diagram illustrates the high-level architecture of the Lambda Calculus CRDT Editor, showing the data flow between the Text CRDT, the Incremental Parser, and the Projectional Editor.

```mermaid
graph TD
    %% Subsystems
    subgraph "Text Layer (CRDT)"
        Doc[EGW Editor]
        OpLog[OpLog]
        Undo[Selective Undo and Redo]
    end

    subgraph "Model Layer"
        Parser[Incremental Parser]
        AST[AST Term]
        ProjNode[ProjNode Tree\n(Stable IDs)]
    end

    subgraph "Projection Layer"
        TreeEditor[TreeEditorState\n(Selection, Drag/Drop)]
        TextEditor[Text View]
        SyncEditor[SyncEditor Facade]
    end

    subgraph "Network"
        Peers((Peers))
        Ephemeral[EphemeralStore\n(Presence)]
    end

    %% Data Flow - Text Edit
    TextEditor -- "insert/delete" --> SyncEditor
    SyncEditor -- "versioned commands" --> Doc
    Doc -- "ops" --> OpLog
    Doc -- "applied change set" --> SyncEditor
    SyncEditor -- "replay changed source" --> Parser
    Parser -- "reparse" --> AST
    AST -- "reconcile" --> ProjNode
    ProjNode -- "update" --> TreeEditor

    %% Data Flow - Tree Edit (Round Trip)
    TreeEditor -- "structural command" --> SyncEditor
    ProjNode -- "source ranges" --> SyncEditor
    SyncEditor -- "published text" --> TextEditor

    %% Synchronization
    SyncEditor <-- "SyncMessage" --> Peers
    Doc -- "command groups" --> Undo

    %% Ephemeral
    TreeEditor -- "cursor/selection" --> Ephemeral
    Ephemeral <-- "broadcast" --> Peers

    %% Styling
    classDef text fill:#e1f5fe,stroke:#01579b,stroke-width:2px;
    classDef model fill:#e8f5e9,stroke:#2e7d32,stroke-width:2px;
    classDef proj fill:#fff3e0,stroke:#ef6c00,stroke-width:2px;
    classDef net fill:#f3e5f5,stroke:#7b1fa2,stroke-width:2px;

    class Doc,OpLog,Undo text;
    class Parser,AST,ProjNode model;
    class TreeEditor,TextEditor,SyncEditor proj;
    class Peers,Ephemeral net;
```

## Key Components

1. **SyncEditor** keeps the text and tree views synchronized. It submits versioned edits and forwards applied changes to Loom.
2. **EGW Editor** owns the replicated text, causal history and selective Undo. A source-equal publication can advance history without a reparse.
3. **ProjNode** carries stable node identities so the tree view can preserve selection and collapsed nodes across edits.
4. **Structural edits** resolve spans against one source. A batch commits in one command and updates the parser once if the source changed.
